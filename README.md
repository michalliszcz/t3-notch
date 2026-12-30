# T3 Notch

A tiny native macOS notch for [T3 Code](https://github.com/pingdotgg/t3code). See which agent threads are running, which one needs your answer and what just finished, without switching windows.

![T3 Notch expanded panel](docs/img/hero.png)

![Compact notch: working and all done](docs/img/compact.png)

## What it does

- **Live thread status** from your local T3 Code and all connected remote environments (Studio, laptops, remote servers via LAN, Tailscale, or T3 Connect): working, goal, waiting, needs approval, needs input, failed, done.
- **One click to jump** into any local or remote thread in T3 Code (`t3code://threads/...`).
- **Settle / Un-settle** threads right from the notch (uses T3 Code's own API through `t3 auth session issue`).
- **Event banners** when a thread completes or asks for input on any environment.
- **Optional Logitech mouse haptics** (MX Master 4 and any Logitech HID++ `0x19B0` mouse over Bluetooth or Logi Bolt): enable from the menu bar (`Mouse haptics (Logitech)`), pick separate vibration patterns for decisions and completed turns, and test them directly. No extra permissions or background polling.
- Works on MacBooks with a hardware notch (small status dot next to it) and on external displays (a pill at the top).
- **Idle cost close to zero**: event-driven `kqueue` watcher on the T3 SQLite file, no polling loop. Reading a snapshot takes about 1 ms.
- English and Polish UI, picked from your system language (`T3NOTCH_LANG=en|pl` to force).

Optional, hidden unless you use it: a resource row for a DaVinci Resolve job queue, a GPU render queue and running uploads. It only shows up when `~/.resolve-lock` or `~/.local/state/{resolve-kolejka,gpu-kolejka,eksport-dostawa}` exist on your Mac.

## Install

Requirements: macOS 15+, T3 Code installed and used at least once (`~/.t3/userdata`).

Build from source (recommended, takes about a minute):

```bash
git clone https://github.com/michalliszcz/t3-notch.git
cd t3-notch
./install.sh
```

Or use the prebuilt Apple Silicon app from [Releases](https://github.com/michalliszcz/t3-notch/releases):

```bash
./install.sh --release
```

The app is ad-hoc signed, not notarized. If you download the zip with a browser, macOS will block it: right-click the app, choose Open, or run `xattr -dr com.apple.quarantine "/Applications/T3 Notch.app"`.

To start it at login: System Settings > General > Login Items > + T3 Notch.

## Privacy and security

T3 Notch is a local, read-mostly viewer. Installing it gives nobody access to your Mac or to anyone else's.

- **No server, no listener, no telemetry.** The app opens no network ports and sends nothing anywhere.
- **Reads** your local T3 Code state (`~/.t3/userdata/state*.sqlite`) in read-only mode, plus T3 Code Desktop's local IndexedDB shell cache (`~/Library/Application Support/t3code-v2/IndexedDB/`) when T3 Code is running so threads from connected remote environments appear automatically without extra connections or credentials.
- **Writes** only when you click Settle / Un-settle: it asks your own `t3` CLI for a short-lived local session (scopes `orchestration:read` + `orchestration:operate`, 12 h TTL) and talks to the T3 Code server running on your machine.
- **SSH remote mode is optional and off by default.** Multi-environment thread visibility works automatically via T3 Code Desktop. If you also want remote `Settle` or Resolve/GPU queue status from another Mac you own, enable an SSH alias from your own `~/.ssh/config`:

  ```bash
  defaults write dev.t3notch.app t3notch.remoteHost my-studio
  # or for one run: T3NOTCH_REMOTE_HOST=my-studio
  ```

  It then runs `ssh my-studio "/Applications/T3 Notch.app/Contents/MacOS/T3Notch" --watch-stream` with your keys. Host aliases and thread ids are validated against a strict character whitelist before they reach `ssh`.

## CLI

```bash
T3Notch --snapshot-json     # print the current state as JSON
T3Notch --watch-stream      # NDJSON stream of changes (used by remote mode)
T3Notch --settle <threadId> # settle one thread
T3Notch --render-preview ./out  # render demo PNGs (the images in this README)
```

## Develop

```bash
swift build
swift test
./scripts/build-app.sh      # dist/T3 Notch.app
```

SwiftUI + AppKit, Swift 6, no third-party dependencies.

## Polski

Natywny notch dla T3 Code: widzisz, które wątki agentów pracują, który czeka na Twoją odpowiedź i co się właśnie skończyło. Obsługuje opcjonalne powiadomienia haptyczne na myszkach Logitech z silnikiem wibracji (np. MX Master 4 po Bluetooth i Logi Bolt - do włączenia w menu paska statusu). Instalacja: `git clone` + `./install.sh`. Aplikacja nic nie wysyła i niczego nie nasłuchuje; tryb zdalny po SSH jest wyłączony, dopóki sam go nie włączysz. Interfejs po polsku włącza się sam przy polskim języku systemu.

## License

MIT

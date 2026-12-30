# T3 Notch

A tiny native macOS notch for [T3 Code](https://github.com/pingdotgg/t3code). See which agent threads are running, which one needs your answer and what just finished, without switching windows.

![T3 Notch expanded panel](docs/img/hero.png)

![Compact notch: working and all done](docs/img/compact.png)

## What it does

- **Live thread status** from your local T3 Code and all connected remote environments (Studio, laptops, remote servers via LAN, Tailscale, or T3 Connect): working, goal, waiting, needs approval, needs input, failed, done.
- **One click to jump** into any local or remote thread in T3 Code (`t3code://threads/...`).
- **Settle / Un-settle** threads right from the notch (uses T3 Code's own API through `t3 auth session issue`).
- **Event banners** when a thread completes or asks for input on any environment.
- **Optional Logitech mouse haptics** (MX Master 4 and any Logitech HID++ `0x19B0` mouse over Bluetooth or Logi Bolt): enable under **Settings → Notifications** or in the menu bar, pick separate vibration patterns for decisions and completed turns, and test them directly. Some devices require [Input Monitoring](#mouse-haptics-on-macos) for T3 Notch.
- Works on MacBooks with a hardware notch (small status dot next to it) and on external displays (a pill at the top).
- **Idle cost close to zero**: event-driven `kqueue` watcher on the T3 SQLite file, no polling loop. Reading a snapshot takes about 1 ms.
- English and Polish UI, picked from your system language (`T3NOTCH_LANG=en|pl` to force).

## Customize your notch

Expand the notch and click the **gear next to the pin**. If the notch is hidden, choose **Settings…** from the T3 Notch menu bar icon. Changes apply immediately and stay on this Mac. The preview uses sample data.

<img src="docs/img/settings.png" width="552" alt="Panel settings with separate visibility controls for Resolve, GPU and uploads">

- **Panel** lets you hide Resolve, GPU or uploads individually. **Auto** includes idle queues when detected and recent uploads. **Active only** shows work in progress, reservations and visible waiting jobs. **T3 Code only** hides all three. Hidden jobs keep running.
- **Threads** lets you choose which completed groups to show and which details to keep. **Single line** removes the project, host, model and activity. You can also hide status labels and elapsed time.
- **Compact bar** can show a title, a short status or just the icon. Displays with a camera cutout always use the compact icon. Queue indicators, completion counts and status animations have their own switches.
- **Notifications** lets you switch attention and completion banners on or off independently of mouse haptics. Resetting banners preserves your vibration choices.

The default layout stays the same on upgrade. Hiding a queue removes its counts and indicators from the notch. It leaves monitoring, remote streams and CLI output intact.

## Mouse haptics on macOS

If **Settings → Notifications** shows a permission warning, choose **Open Input Monitoring…**.

- **First setup.** Enable **T3 Notch**. If it is missing, click **+** and select it in Applications.
- **Already enabled, but still blocked after an update?** macOS may have saved permission for the previous build. Select the **T3 Notch** row and click **−** to remove just that entry. Click **+**, choose **T3 Notch** in Applications and enable it again.

Reopen T3 Notch if prompted. In **Notifications**, click **Check again** if the warning is still visible. When your mouse name appears, rest your hand on it and click **Test vibration**. Check access in the app itself. Running the executable in a terminal can use different permissions.

macOS protects some mouse interfaces, including the Bluetooth MX Master 4 tested here. T3 Notch uses brief HID++ exchanges to identify the haptic feature and confirm playback. It does not record keystrokes or mouse movements. You can leave haptics off and use banners without granting this access. [Apple explains what Input Monitoring allows](https://support.apple.com/guide/mac-help/mchl4cedafb6/mac).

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
- **Writes to T3 Code** only when you click Settle / Un-settle. It asks your own `t3` CLI for a short-lived local session (scopes `orchestration:read` + `orchestration:operate`, 12 h TTL) and talks to the T3 Code server running on your machine.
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
T3Notch --haptic-status      # check access and device response without vibrating
T3Notch --test-haptic decision   # manually play a test pattern
T3Notch --render-preview ./out  # render sample panels and compact bars
```

## Develop

```bash
swift build
swift test
./scripts/build-app.sh      # dist/T3 Notch.app
```

SwiftUI + AppKit, Swift 6, no third-party dependencies.

## Polski

Na pasku u góry ekranu widzisz, które wątki T3 Code pracują, które czekają na Twoją odpowiedź i co się właśnie skończyło. Jeśli masz macOS po polsku, aplikacja też będzie po polsku.

Najedź na pasek i kliknij **zębatkę obok pinezki**. W karcie **Panel** możesz ukryć kolejki Resolve i GPU albo wybrać **Tylko aktywne**. Jeśli chcesz schować też wrzuty, kliknij **Tylko T3 Code**. Zadania dalej działają. Zmiany od razu widać w podglądzie, a aplikacja zapamięta je na tym Macu.

W karcie **Wątki** wybierz **Jeden wiersz**, żeby zmieścić więcej wątków. W karcie **Pasek** możesz zostawić samą ikonę. W **Powiadomieniach** ustawisz osobno banery i wibracje myszki Logitech z haptyką, np. MX Master 4.

Gdy T3 Notch zgłasza brak zgody macOS, otwórz **Powiadomienia** i kliknij **Monitorowanie wprowadzania…**.

- **Pierwsza konfiguracja.** Włącz **T3 Notch**. Jeśli go brakuje, kliknij **+** i wybierz T3 Notch z folderu Aplikacje.
- **Zgoda już włączona?** Po aktualizacji T3 Notch system może nadal pamiętać zgodę dla poprzedniej wersji aplikacji. Jeśli ostrzeżenie wraca, zaznacz nazwę **T3 Notch** i kliknij **−**. Usuniesz tylko ten wpis. Kliknij **+**, wybierz **T3 Notch** z folderu Aplikacje i włącz dostęp.

Otwórz T3 Notch ponownie, jeśli macOS o to poprosi. Jeśli w **Powiadomieniach** nadal widzisz ostrzeżenie, kliknij **Sprawdź ponownie**. Gdy pojawi się nazwa myszki, połóż na niej rękę i kliknij **Testuj wibrację**. [Opis uprawnienia w macOS](https://support.apple.com/pl-pl/guide/mac-help/mchl4cedafb6/mac).

Instalacja z kodu źródłowego wymaga `git clone` i `./install.sh`. [Gotowa aplikacja na Maca z Apple Silicon](https://github.com/michalliszcz/t3-notch/releases) jest też do pobrania. Połączenie zdalne przez SSH jest domyślnie wyłączone.

## License

MIT

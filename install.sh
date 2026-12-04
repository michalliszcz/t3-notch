#!/usr/bin/env bash
# T3 Notch installer. Run from a cloned repo:
#   ./install.sh           build from source (Swift 6 / Xcode 16+), install to /Applications
#   ./install.sh --release download the prebuilt Apple Silicon zip from GitHub Releases
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="/Applications/T3 Notch.app"
[ "$(uname -s)" = "Darwin" ] || { echo "T3 Notch runs on macOS only."; exit 1; }

if [ "${1:-}" = "--release" ]; then
  TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
  URL="https://github.com/michalliszcz/t3-notch/releases/latest/download/T3-Notch.zip"
  echo "==> Downloading $URL"
  curl -fsSL "$URL" -o "$TMP/T3-Notch.zip"
  ditto -x -k "$TMP/T3-Notch.zip" "$TMP"
  SRC="$TMP/T3 Notch.app"
else
  "$ROOT/scripts/build-app.sh"
  SRC="$ROOT/dist/T3 Notch.app"
fi

pkill -x T3Notch 2>/dev/null || true
rm -rf "$APP"
ditto "$SRC" "$APP"
# Ad-hoc signed build: clear the quarantine flag so Gatekeeper lets it start.
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
open "$APP"
echo "==> Installed $APP"
echo "    Start at login: System Settings > General > Login Items > + T3 Notch"

#!/bin/bash
# Build SC101 Manager from source and install it in ~/Applications.
# Usage: ./install.sh            build the app (and the sc101 CLI) and install the app
#        ./install.sh --cli      also copy the sc101 CLI to ~/.local/bin
set -euo pipefail

cd "$(dirname "$0")"
APP_NAME="SC101 Manager"
DEST="$HOME/Applications/$APP_NAME.app"

it() { [[ "$(defaults read -g AppleLocale 2>/dev/null)" == it* ]]; }
say() { if it; then echo "$2"; else echo "$1"; fi; }

command -v swift >/dev/null || { say "Swift not found: install Xcode or the Command Line Tools (xcode-select --install)." \
  "Swift non trovato: installa Xcode o i Command Line Tools (xcode-select --install)."; exit 1; }

# Quitting the app ejects its disks: never replace it while it runs.
if pgrep -xq "$APP_NAME"; then
  say "$APP_NAME is running. Eject the disks and quit it (Esci / Cmd-Q), then run this again. Nothing was changed." \
      "$APP_NAME è aperta. Espelli i dischi e chiudila (Esci / Cmd-Q), poi rilancia. Non ho cambiato nulla."
  exit 1
fi

say "Building (release)..." "Compilo (release)..."
swift build -c release --product SC101ManagerApp
swift build -c release --product sc101
BIN="$(swift build -c release --show-bin-path)"

STAGE="$(mktemp -d)/$APP_NAME.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp App/Info.plist "$STAGE/Contents/Info.plist"
cp Icon/AppIcon.icns "$STAGE/Contents/Resources/AppIcon.icns"
cp "$BIN/SC101ManagerApp" "$STAGE/Contents/MacOS/$APP_NAME"
codesign --force --sign - "$STAGE" >/dev/null 2>&1

mkdir -p "$HOME/Applications"
if [[ -e "$DEST" ]]; then
  if [[ "$(defaults read "$DEST/Contents/Info" CFBundleIdentifier 2>/dev/null)" != "com.andrea.sc101manager" ]]; then
    say "$DEST exists and is not SC101 Manager: stopping, nothing changed." \
        "$DEST esiste e non è SC101 Manager: mi fermo, non ho cambiato nulla."
    exit 1
  fi
  rm -rf "$DEST"
fi
mv "$STAGE" "$DEST"
say "Installed: $DEST" "Installata: $DEST"

if [[ "${1:-}" == "--cli" ]]; then
  mkdir -p "$HOME/.local/bin"
  cp "$BIN/sc101" "$HOME/.local/bin/sc101"
  say "CLI: ~/.local/bin/sc101" "CLI: ~/.local/bin/sc101"
fi

say "First launch: allow 'Local Network' access when macOS asks, or the SC101 can't be found." \
    "Primo avvio: consenti l'accesso alla 'Rete locale' quando macOS lo chiede, altrimenti l'SC101 non viene trovato."

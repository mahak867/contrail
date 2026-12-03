#!/usr/bin/env bash
# One-time setup inside WSL (Ubuntu 22.04/24.04) for building Contrail with xtool.
# Safe to re-run: it skips anything already installed.
set -euo pipefail

echo "== System packages (usbmuxd talks to the iPhone; libfuse2 lets the xtool AppImage run)"
sudo apt-get update
sudo apt-get install -y usbmuxd libimobiledevice-utils curl git unzip \
  || true
sudo apt-get install -y libfuse2t64 2>/dev/null || sudo apt-get install -y libfuse2

echo "== Swift toolchain"
if command -v swift >/dev/null 2>&1; then
  swift --version
else
  echo "Installing Swift with swiftly (the official installer from swift.org)..."
  cd /tmp
  curl -fLO "https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz"
  tar zxf "swiftly-$(uname -m).tar.gz"
  ./swiftly init
  # shellcheck disable=SC1091
  . "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"
  hash -r
  swift --version
  cd - >/dev/null
fi

echo "== xtool"
if command -v xtool >/dev/null 2>&1; then
  xtool --help | head -2
else
  curl -fL "https://github.com/xtool-org/xtool/releases/latest/download/xtool-$(uname -m).AppImage" -o /tmp/xtool
  chmod +x /tmp/xtool
  sudo mv /tmp/xtool /usr/local/bin/xtool
  xtool --help | head -2
fi

cat <<'MSG'

Done. Next:
  1. Download Xcode.xip in your Windows browser from
     https://developer.apple.com/download/all/?q=Xcode  (free Apple ID is enough)
     It lands in C:\Users\<you>\Downloads, which WSL sees as /mnt/c/Users/<you>/Downloads.
  2. Run:  xtool setup
     - choose 1 (Password) for a free Apple ID, or 0 (API key) with a paid developer account
     - type your Apple ID and 2FA code into xtool itself (they go only to Apple)
     - give it the path to Xcode.xip, e.g. /mnt/c/Users/<you>/Downloads/Xcode_27.1.xip
  3. Connect the iPhone (see WINDOWS.md for USB passthrough), then:  ./dev.sh
MSG

#!/usr/bin/env bash
# Installs the λambda app: a launcher with the λ icon that opens Neovim in Ghostty and shows
# the λ in the dock / taskbar while it runs. Safe to run again.
#
#     bash nvim/scripts/logo/install.sh        (setup.sh runs this for you)
#
# Linux: a .desktop launcher; Ghostty runs with its own app ID (dev.lambda.nvim), so the
#   taskbar shows the λ icon for it. Undo: delete ~/.local/share/applications/dev.lambda.nvim.desktop
#   and ~/.local/share/icons/hicolor/*/apps/lambda-nvim.png
# macOS: ~/Applications/λambda.app (Launchpad, Spotlight, Dock). It opens its own Ghostty
#   instance with Ghostty's macos-icon = custom set to the λ, so the Dock shows the λ for that
#   window, and that instance quits when Neovim does. Undo: delete ~/Applications/λambda.app
#
# Icons come from assets/logo (made by render.py).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
assets=$(cd "$here/../../assets/logo" && pwd)

install_mac() {
  local app="$HOME/Applications/λambda.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp "$assets/lambda.icns" "$app/Contents/Resources/lambda.icns"
  cp "$assets/lambda-1024.png" "$app/Contents/Resources/lambda.png"
  cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>λambda</string>
  <key>CFBundleDisplayName</key><string>λambda</string>
  <key>CFBundleIdentifier</key><string>dev.lambda.nvim</string>
  <key>CFBundleExecutable</key><string>lambda</string>
  <key>CFBundleIconFile</key><string>lambda</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>3.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
  # The launcher hands off to Ghostty and exits (LSUIElement: it never sits in the Dock itself).
  # Apps started from the Dock get a bare PATH, so it passes one that finds the nvim wrapper
  # (:refresh) and Homebrew's nvim, ollama…
  cat > "$app/Contents/MacOS/lambda" <<'LAUNCHER'
#!/bin/bash
here="$(cd "$(dirname "$0")/.." && pwd)"
path="$HOME/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
nvim="$HOME/.local/bin/nvim"
[[ -x $nvim ]] || nvim=$(PATH=$path command -v nvim)
exec /usr/bin/open -na Ghostty.app --env "PATH=$path" --args \
  --macos-icon=custom --macos-custom-icon="$here/Resources/lambda.png" \
  --quit-after-last-window-closed=true --command="$nvim"
LAUNCHER
  chmod +x "$app/Contents/MacOS/lambda"
  local lsreg=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  if [[ -x $lsreg ]]; then "$lsreg" -f "$app" >/dev/null 2>&1 || true; fi
  touch "$app"
  echo "installed $app"
}

install_linux() {
  local data="${XDG_DATA_HOME:-$HOME/.local/share}"
  local app_id=dev.lambda.nvim
  for s in 16 22 24 32 48 64 128 256 512; do
    local dir="$data/icons/hicolor/${s}x${s}/apps"
    mkdir -p "$dir"
    cp "$assets/lambda-$s.png" "$dir/lambda-nvim.png"
  done
  # The nvim wrapper (for :refresh) if it's installed, else whatever nvim is on PATH.
  local nvim_bin="$HOME/.local/bin/nvim"
  [[ -x $nvim_bin ]] || nvim_bin=$(command -v nvim)
  local ghostty_bin
  ghostty_bin=$(command -v ghostty)
  mkdir -p "$data/applications"
  cat > "$data/applications/$app_id.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=λambda
GenericName=Text Editor
Comment=Neovim, v3 Lambda, in Ghostty
Exec=$ghostty_bin --class=$app_id -e $nvim_bin %F
Icon=lambda-nvim
Terminal=false
StartupNotify=true
StartupWMClass=$app_id
Categories=Utility;TextEditor;
Keywords=neovim;nvim;vim;editor;lambda;
MimeType=text/plain;text/x-c++src;text/x-c++hdr;text/x-csrc;text/x-chdr;text/x-python;text/x-lua;text/markdown;
DESKTOP
  command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q -f -t "$data/icons/hicolor" 2>/dev/null || true
  command -v update-desktop-database >/dev/null && update-desktop-database -q "$data/applications" 2>/dev/null || true
  command -v kbuildsycoca6 >/dev/null && kbuildsycoca6 --noincremental >/dev/null 2>&1 || true
  echo "installed λambda ($app_id)"
}

if [[ $(uname) == Darwin ]]; then install_mac; else install_linux; fi

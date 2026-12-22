#!/usr/bin/env bash
# One-time setup for a machine (Linux or macOS). Safe to run again.
#
#     bash ~/.config/nvim/scripts/setup.sh
#
# 1. Links the nvim wrapper (scripts/refresh/nvim) as ~/.local/bin/nvim, which is what lets
#    :refresh restart Neovim in place.
# 2. Makes sure ~/.local/bin comes first on PATH (adds one line to ~/.zshrc and/or ~/.bashrc
#    if it isn't already there), so typing `nvim` goes through the wrapper.
# 3. Installs the Alif app with the ا icon (scripts/logo/install.sh).
# 4. Says what's still missing for the memory diagram and the tutor.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mac=false; [[ $(uname) == Darwin ]] && mac=true

# 1. the wrapper
mkdir -p "$HOME/.local/bin"
ln -sfn "$here/refresh/nvim" "$HOME/.local/bin/nvim"
chmod +x "$here/refresh/nvim"
echo "linked ~/.local/bin/nvim → scripts/refresh/nvim"

# 2. PATH
line='export PATH="$HOME/.local/bin:$PATH" # Alif: nvim wrapper for :refresh'
rcs=()
$mac && rcs+=("$HOME/.zshrc")
[[ -f $HOME/.bashrc ]] && rcs+=("$HOME/.bashrc")
[[ -f $HOME/.zshrc && ! " ${rcs[*]} " =~ " $HOME/.zshrc " ]] && rcs+=("$HOME/.zshrc")
for rc in "${rcs[@]}"; do
  touch "$rc"
  if ! grep -qF 'nvim wrapper for :refresh' "$rc"; then
    printf '\n%s\n' "$line" >> "$rc"
    echo "added ~/.local/bin to PATH in ${rc/#$HOME/\~}"
  fi
done

# 3. the app
bash "$here/logo/install.sh"

# 4. what's missing
missing=()
command -v ghostty >/dev/null || [[ -d /Applications/Ghostty.app ]] || command -v kitty >/dev/null \
  || missing+=("Ghostty or kitty for images (LaTeX preview, Codex logo): ghostty.org/download or sw.kovidgoyal.net/kitty")
if $mac; then
  { command -v clang++ >/dev/null && command -v lldb >/dev/null; } || missing+=("clang + lldb for the memory diagram: xcode-select --install")
  command -v ollama >/dev/null || [[ -d /Applications/Ollama.app ]] || missing+=("Ollama for the tutor: brew install ollama, then in Neovim /tutor download")
else
  { /usr/bin/python3 -c 'import cairo, gi, PIL' 2>/dev/null && command -v mpv >/dev/null && command -v ffmpeg >/dev/null; } \
    || missing+=("Python, Pango, mpv and ffmpeg for the Quran reader (Arch): sudo pacman -S python-gobject python-cairo python-pillow mpv ffmpeg")
  { command -v g++ >/dev/null && command -v gdb >/dev/null; } || missing+=("g++ + gdb for the memory diagram: sudo apt install g++ gdb")
  command -v ollama >/dev/null || [[ -x $HOME/.local/bin/ollama ]] || missing+=("Ollama for the tutor: ollama.com/download, then in Neovim /tutor download")
fi
if ((${#missing[@]})); then
  echo; echo "still needed:"
  for m in "${missing[@]}"; do echo "  - $m"; done
fi
echo; echo "open a new terminal (or: source your shell rc) so PATH picks up the wrapper."

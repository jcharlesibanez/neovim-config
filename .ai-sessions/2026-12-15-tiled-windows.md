# Tiled windows

Date: 2026-12-15 · Agent: Claude Code, Claude Opus 5.5

## Summary
The request was to commit the Neovim edits left after v3.4.6 as version 3.5. They make panels open as tiles: ordinary windows that split the screen, instead of floating layers or new tabs. They also add a shell inside each tile and a simpler startup screen. The agent reviewed and tested these existing edits and restored the explorer; it did not write the rest.

## Changes

### 1. Open panels as tiles, with a shell in each

**Asked:**
> oh commit those too. as 3.5

**Did:**
- `Ctrl+Q` opens a new tile and `Ctrl+C` closes one, asking first if there is unsaved work or a running terminal. A new tile splits the current one along its longer side.
- `F4` or `Ctrl+Space` toggles a shell that covers the current tile.
- Tiles show a number and a name. `Ctrl+L` and `Ctrl+1` to `Ctrl+9` move between them, also while typing a command.
- The Quran reader, mushaf, tutor, memory diagram and `:commands` open as tiles. Running `:Diagram` in an empty tile asks which source file to draw.
- Startup shows only the art. The home folder grid no longer opens.
- The bottom status line is hidden and dividers are drawn as lines.
- The Claude Code and Codex panels (`<leader>cc`, `<leader>co`) are no longer loaded.

Tested in a terminal: new, next and close tile, the shell keys, `:commands`, the explorer, `:Quran`, the diagram, opening the tutor, and `nvim quran`. No errors were reported. The mushaf, tutor replies and the multi-file diagram menu were not tested.

**Why:** One way to place windows means every panel can be moved to, numbered and closed alike. `home.lua` and `agents.lua` stay in the repository but nothing loads them. `nvim quran` now leaves an empty tile beside the reader.

**Code:** `nvim/lua/alif/windows.lua`, `nvim/lua/alif/shell.lua`, `nvim/lua/alif/startup.lua`, `nvim/lua/alif/memdiag.lua`, `show_in_empty_tile`

### 2. Let `nvim quran` fill the window, and fix `q`

**Asked:**
> Fix nvim quran

**Did:** `nvim quran` now puts the reader in the startup window instead of splitting it, so no empty tile is left beside it. `q` in the reader closes its tile, or quits Neovim when the reader is the only window. Tested in a terminal with `nvim quran`, a new tile beside it, and `:Quran` from a file, pressing `q` in each case. The mushaf was not changed or tested.

**Why:** Section 1 made the reader always split, even at startup. `q` still ran `tabclose`, which fails when there is only one tab. It now uses the same close function as `Ctrl+C`.

**Code:** `nvim/lua/alif/quran.lua`, `M.open`, `setup_buffer`

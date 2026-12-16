# Explorer closed at startup

Date: 2026-12-15 · Agent: Claude Code, Claude Opus 5.5

## Summary
The file explorer (the sidebar that lists files) should be available but not open by itself. Starting Neovim on a folder, as in `nvim .`, now shows only the startup art. `F2`, `<leader>e` and `<leader>o` still open the explorer.

## Changes

### 1. Keep the explorer closed when starting on a folder

**Asked:**
> add back the explorer but make it so it doesnt show up by default.

**Did:** Starting on a folder still makes it the working directory, but no longer opens the explorer. The art drawing moved into `show_art`, which both startup paths use. Tested in a terminal by starting with no arguments, on a folder and on a file, then pressing the explorer keys.

**Why:** Only the automatic opening was unwanted, so the explorer's settings and keys are unchanged. Choosing a folder on the home screen still opens the explorer, because that is a deliberate choice to browse it.

**Code:** `nvim/lua/alif/startup.lua`, `show_art`, `M.setup`

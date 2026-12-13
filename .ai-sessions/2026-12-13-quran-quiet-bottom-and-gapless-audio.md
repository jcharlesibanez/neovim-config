# Quran: a quiet bottom line and gapless recitation

Date: 2026-12-13 · Agent: Claude Code (Claude Opus 5.5)

## Summary
The user asked for two fixes to the `:Quran` reader. The status text at the bottom of the screen is gone. Recitation now plays a surah continuously instead of stopping and starting at every verse. Nothing is left to do.

## Changes

### 1. Remove the text under the reader

**Asked:**
> for the quran, remove that gray and white text that appears the bottom

**Did:** The player no longer echoes "▶ 55:3 Mahmoud Khalil Al-Husary ␣ pause · s stop" (the gray text). The reader and the mushaf also hide Neovim's ruler (the white "41,0-1 1%" cursor position) and `showcmd` (keys typed so far), the same way they already hide the statusline. Both come back when you leave the Quran window. Checked that the module still loads headless.

**Why:** These options are global in Neovim, so they are saved on entering the Quran buffer and restored on leaving, like `laststatus` already was. The mushaf's page description ("Page 531 · Juz 27") stays when nothing is reciting, because it was not part of the request.

**Code:** `nvim/lua/alif/quran.lua`, `hide`, `restore`, `M.stop`, `M.toggle_pause`; `nvim/lua/alif/quran_mushaf.lua`, `hide`, `restore`

### 2. Play a surah without a break between verses

**Asked:**
> theres an issue with the verses audio. for some reason when i play a surah, at the end of every verse the audio stops, then in the next verse it restarts. it should not do this. it should just play the surah continuously it shouldn't stop then start again.

**Did:** The recitation comes as one MP3 file per verse. Each used to play in its own `afplay` process, and opening the audio device for each one left a break. A new helper, `native/quran_audio.swift`, keeps one audio engine (Apple's AVAudioEngine) open and queues the files back to back. Neovim sends it `add <id> <path>`, `pause` and `resume` lines; it answers `start <id>` when a verse begins and `idle` when the queue runs dry. Neovim downloads up to three verses ahead and moves the verse highlight on each `start`. The helper is compiled with `swiftc` into Neovim's cache on first use, like the verse typesetter. Without `swiftc`, the old `afplay` path is kept as a fallback. Tested headless: the build, two verses back to back, pause, resume and the final stop.

**Why:** Only `afplay` is guaranteed on macOS (no mpv or ffmpeg), and it cannot queue files. A small Swift helper matches how the reader already uses native code. Joining the MP3 files into one would need every verse downloaded first, which is slow for long surahs.

**Code:** `native/quran_audio.swift`; `nvim/lua/alif/quran.lua`, `audio_player`, `feed`, `on_event`, `start_gapless`, `began`, `play_next`, `M.play`, `M.recite`, `M.toggle_pause`

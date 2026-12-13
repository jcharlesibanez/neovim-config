# Quran: a quiet bottom line and gapless recitation

Date: 2026-12-13 · Agent: Claude Code (Claude Opus 5.5)

## Summary
The user asked for two fixes to the `:Quran` reader. The status text at the bottom of the screen is gone. Recitation now plays each surah from one continuous recording, downloaded in advance, instead of stopping and starting at every verse. Nothing is left to do.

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

### 3. Recite each surah from one recording, downloaded in advance

**Asked:**
> yes build the full surah version. make sure the verse selection timing also still works.
> download the entire quran in advance.

**Did:** quran.com's CDN has the same reciter as one MP3 per surah, and its API gives each verse's start and end time in milliseconds. Those times for all 6,236 verses are now bundled in `assets/quran/timings.json` (each verse ends where the next begins, which was checked). The Swift player takes a time range per verse (`add <id> <fromMs> <toMs> <path>`) and converts every range to one output format, so recordings with different sample rates can share a queue. The reader still queues one verse at a time, so highlighting, clicking a verse and reciting a selection work as before. Neighbouring ranges of one file join seamlessly. These recordings leave out the basmala, so it still comes from Al-Fatihah's first verse. `M.download_all` downloads all 114 surah recordings (about 1.2 GB) one after another when the reader opens. Playing a surah downloads that one first. Until a surah's recording is downloaded, its verses use the per-verse recordings. Tested headless: the basmala followed by 112:2–3 played with the expected lengths and stopped after the selection.

**Why:** One recording per surah gives the reciter's own continuous flow. Playing it as verse ranges keeps the reader in sync without seeking or timers. The trade-off is quality: the surah recordings are 64 kbps, the per-verse ones 128 kbps.

**Code:** `native/quran_audio.swift`, `read`, `add`; `nvim/lua/alif/quran.lua`, `verse_range`, `source`, `prefetch`, `M.download_all`, `feed`, `M.play`, `M.open`; `nvim/assets/quran/timings.json`

# Build in Xcode

Date: 2026-12-17 · Agent: Claude Code, Claude Opus 5.5

## Summary
`:build` (and `:Build`) now does what Cmd+R does in Xcode when the working directory holds an Xcode project. Xcode builds the app and opens it in the iOS Simulator. When there is no Xcode project, `:build` still builds a CMake project as before. With neither, it prints an error. The Xcode path has not yet been run end to end on a real project.

## Changes

### 1. Run the Xcode project from `:build`

**Asked:**
> add a `:build` command that builds the thing in xcode and opens an iOS preview. i already have a thing in xcode set up for this Command+R. Can you just like run that? if it doesn't work in a directory, just print an err msg.

**Did:** `:build` first looks for an `.xcworkspace` or `.xcodeproj` in the working directory, then in each parent folder up to the Git root. If it finds one, it asks Xcode through AppleScript (macOS's app-scripting language) to open the project and start its "run" action. That uses the scheme and simulator already chosen in Xcode, exactly like Cmd+R. The script runs in the background and waits for the result. If the build fails, Neovim shows the error and Xcode comes to the front. If there is no Xcode project, `:build` falls back to the existing CMake build. If there is no CMake project either, it prints "Nothing to build here". Tested headlessly with fake project folders: no project, a project, a subfolder of a project, and a workspace next to a project. The AppleScript was compiled against Xcode's scripting dictionary but not run, so a real build has not been tried yet.

**Why:** Xcode's own "run" command reuses the setup the user already has, so Neovim needs no scheme or simulator settings and no `xcodebuild` plus `simctl` steps. A workspace wins over a project, because apps with CocoaPods or package dependencies only build from the workspace. The first `:build` may show a macOS prompt asking to let the terminal control Xcode.

**Code:** `nvim/lua/alif/workbench.lua`, `xcode_project`, `xcode_script`, `xcode_run`, `M.build`

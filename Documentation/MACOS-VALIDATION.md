# Mac Catalyst validation — December 4, 2026

Project: `/Users/tylerhostager/Documents/Xcode Projects/DevTools-MacOS/DevTools-MacOS.xcodeproj`
Scheme and target: `DevTools-MacOS`

## Build

Discovered the project using `xcodebuild -list -project DevTools-MacOS.xcodeproj` and destinations using `xcodebuild -showdestinations -project DevTools-MacOS.xcodeproj -scheme DevTools-MacOS`.

`bash Scripts/build-macos.sh` compiled the Release Mac Catalyst app on this Mac. The script uses `platform=macOS,variant=Mac Catalyst`, unsigned local compilation, and project-local build output. The linker provides an ad hoc signature; this is not a Developer ID or App Store distribution build.

Warnings include an existing Swift concurrency capture in tab preview restoration, a missing optional Metal toolchain search path, a stale iPhone framework search path inherited from the source project, and skipped App Intents metadata extraction. These did not prevent compilation or launch.

## Automated checks

- `npm ci --ignore-scripts` installed the project's dependencies.
- `npm test`: 47 passed, zero failed.
- `npm run check`: resource syntax, bootstrap, isolated page-tool syntax and standalone project checks passed.

## Live Mac checks

Launched the app built in this project, independently of installed iPad build 4.

- Loaded `https://example.com` and observed the webpage in the accessibility tree.
- Command-T created a second tab.
- Command-Shift-W closed the second tab and restored the first.
- Identified the test app's active WebKit webpage process from that app's system logs, then sent SIGTERM only to that process. Observed the per-tab recovery message and Reload page action.
- Clicked Reload page and observed Example Domain restored.
- Opened the developer console and observed its editable input and resize control.

The deliberate process termination tests recovery, not the underlying GPU crash. It is not evidence of long-session stability or complete desktop feature parity.

## Remaining scope

No signed archive, App Store submission, installed-app replacement, Git commit, remote push, or account change was performed. This new project folder has no Git repository. Mac Safari extension packaging, internal media capture/FFmpeg, authenticated popup flows, comprehensive file operations, accessibility audit, and sustained memory/GPU testing remain unverified or outside this initial build. The Mac project is an independent snapshot; changes do not synchronize with iOS automatically.

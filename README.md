# DevTools-MacOS

Dedicated Mac Catalyst source project, located at `/Users/tylerhostager/Documents/Xcode Projects/DevTools-MacOS`.

Open `DevTools-MacOS.xcodeproj`, select the `DevTools-MacOS` scheme and **My Mac (Mac Catalyst)**.

For an unsigned local compile:

```sh
bash Scripts/build-macos.sh
```

The app is generated at `Build/Products/Release-maccatalyst/DevTools-MacOS.app`. This command does not install or replace the existing app in Applications. Signing configuration and bundle identifiers are inherited from the source checkout; a signed distributable has not been prepared.

## Current scope

This is an independent source snapshot from `/Users/tylerhostager/Downloads/DevTools-iOS 2`, branch `test-2`, including its uncommitted release work as of December 4, 2026. Changes do not automatically sync between folders. No Git history was copied or initialized.

The Mac app uses the current release page-tools feature set. Internal media capture, recording and FFmpeg are excluded. The iOS Safari and share extension targets are excluded from the Mac build; their source assets remain for existing shared tests. Mac Safari extension packaging is future work.

Webpage termination now presents recovery in the affected tab with a Reload page action. Blank Start Page tabs do not display a termination alert. The existing independent script-message controllers for popup tabs are preserved. Reloading can discard unsaved webpage state; the app does not reload automatically.

Mac menu commands include Command-T for a browser tab, Command-Shift-W to close a browser tab, Command-R to reload and Command-[ / Command-] for history. Command-W retains the system window behavior.

The installed iPad build previously logged a WebKit GPU crash. These recovery changes do not establish or fix that GPU crash's underlying cause.

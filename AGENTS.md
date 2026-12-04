# DevTools-MacOS workflow

This is a standalone Mac Catalyst project copied from the local DevTools-iOS 2 checkout on December 4, 2026. It currently has no Git repository. Preserve local changes; do not commit, push, upload, or change signing/account settings without a request.

Use DevTools-MacOS.xcodeproj and its DevTools-MacOS scheme. Discover destinations with xcodebuild -showdestinations. Build locally with bash Scripts/build-macos.sh. Build products belong under Build/; temporary logs belong under work/.

The Mac build currently uses the release page-tools feature set. SafariExtension and ActionExtension source files are retained for shared asset tests; those extension targets are not built or embedded in the Mac app. Do not imply that internal media capture or Mac Safari integration has been validated.

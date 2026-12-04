#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project DevTools-MacOS.xcodeproj -scheme DevTools-MacOS \
  -configuration Release -destination 'platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath Build/DerivedData CODE_SIGNING_ALLOWED=NO build

#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
entitlement_check_dir=$(mktemp -d)
trap 'rm -rf "$entitlement_check_dir"' EXIT
# Models uses Foundation only; omit its unused UIKit import for this host-side check.
sed '/^import UIKit$/d' Shared/Models.swift > "$entitlement_check_dir/Models.swift"
xcrun swiftc "$entitlement_check_dir/Models.swift" Tests/EntitlementChecks.swift -o "$entitlement_check_dir/entitlement-checks"
"$entitlement_check_dir/entitlement-checks"
xcrun swiftc -D DEVTOOLS_INTERNAL_PRO -D DEVTOOLS_INTERNAL_FEATURES "$entitlement_check_dir/Models.swift" Tests/InternalProChecks.swift -o "$entitlement_check_dir/internal-pro-checks"
"$entitlement_check_dir/internal-pro-checks"

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
python3 - "$check_dir/PluginTestSession.swift" <<'PYTHON'
from pathlib import Path
import sys
source=Path('Plugins/PluginsView.swift').read_text()
start=source.index('@MainActor\nfinal class PluginTestSession')
end=source.index('\nstruct PluginTestBanner',start)
Path(sys.argv[1]).write_text('import Foundation\nimport Combine\n'+source[start:end])
PYTHON
xcrun swiftc -parse-as-library Plugins/PluginLibrary.swift "$check_dir/PluginTestSession.swift" Tests/PluginTestSessionChecks.swift -o "$check_dir/session-checks"
"$check_dir/session-checks"

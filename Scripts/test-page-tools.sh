#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
page_tool_checks=$(mktemp -d)
trap 'rm -rf "$page_tool_checks"' EXIT
xcrun swiftc -parse-as-library Plugins/PluginLibrary.swift Tests/PageToolLibraryChecks.swift -o "$page_tool_checks/library-checks"
xcrun swiftc -parse-as-library Plugins/PluginLibrary.swift Tests/PageToolImportChecks.swift -o "$page_tool_checks/import-checks"
"$page_tool_checks/import-checks"
"$page_tool_checks/library-checks"
# Compile the actual BrowserTab distribution handler, without internal media code.
# A minimal SharedStore stub prevents modifying real app preferences in this host test.
python3 - "$page_tool_checks/WebKitChecks.swift" <<'PY'
from pathlib import Path
import sys
source = Path('Browser/BrowserController.swift').read_text()
start = source.index('    func userContentController(')
end = source.index('\n    func webView(', start)
template = Path('Tests/PageToolWebKitChecks.swift.in').read_text()
link_start = source.index('    func handle(_ url: URL)')
link_end = source.index('\n#if DEVTOOLS_INTERNAL_FEATURES\n    private func handleDownloadLink', link_start)
Path(sys.argv[1]).write_text(template.replace('    // ACTUAL_RELEASE_HANDLER', source[start:end])
                           .replace('    // ACTUAL_LINK_HANDLER', source[link_start:link_end]))
PY
xcrun swiftc "$page_tool_checks/WebKitChecks.swift" -o "$page_tool_checks/webkit-checks"
"$page_tool_checks/webkit-checks" "$PWD"

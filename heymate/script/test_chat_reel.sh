#!/usr/bin/env bash
# Run the chat reel parser tests without launching or signing HeyMate.
# The full app/test target is still checked by scripts/typecheck.sh --tests.
set -euo pipefail
REEL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REEL_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/heymate-chat-reel.XXXXXX")"
trap 'rm -rf "$REEL_TEST_DIR"' EXIT
python3 - "$REEL_ROOT" "$REEL_TEST_DIR" <<'PY'
from pathlib import Path
import sys, shutil
root, scratch = map(Path, sys.argv[1:])
source = scratch/'Sources/HeyMate'; source.mkdir(parents=True)
tests = scratch/'Tests/HeyMateTests'; tests.mkdir(parents=True)
(scratch/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "HeyMateChatReel", platforms: [.macOS(.v14)],
    products: [.library(name: "HeyMate", targets: ["HeyMate"])],
    targets: [.target(name: "HeyMate", swiftSettings: [.defaultIsolation(MainActor.self)]),
              .testTarget(name: "HeyMateTests", dependencies: ["HeyMate"])],
    swiftLanguageModes: [.v5])
''')
app = root/'HeyMate'
for name in ['ChatReel', 'OpenUILang', 'CompanionPrompts']:
    shutil.copy2(app/f'{name}.swift', source/f'{name}.swift')
# The markdown parser and word reveal, without the SwiftUI views after them.
markdown = (app/'ChatMarkdownText.swift').read_text().split('struct ChatMarkdownText: View', 1)[0]
(source/'ChatMarkdownParser.swift').write_text(markdown)
# The sketch-name table, without the reel's views.
view = (app/'ChatReelView.swift').read_text()
start = view.index('nonisolated enum ChatReelSketch')
end = view.index('// MARK: - Bars', start)
(source/'ChatReelSketch.swift').write_text('import AppKit\n\n' + view[start:end])
for name in ['ChatReelParserTests', 'ChatMarkdownParserTests']:
    shutil.copy2(root/f'HeyMateTests/{name}.swift', tests/f'{name}.swift')
PY
cd "$REEL_TEST_DIR"
swift test 2>&1 | tail -30

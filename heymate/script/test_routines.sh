#!/usr/bin/env bash
# Run production routine models/scheduler tests without launching HeyMate.
# Xcode's scripts/typecheck.sh --tests also checks the full integration target.
set -euo pipefail
ROUTINE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROUTINE_TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/heymate-routines.XXXXXX")"
trap 'rm -rf "$ROUTINE_TEST_DIR"' EXIT
python3 - "$ROUTINE_ROOT" "$ROUTINE_TEST_DIR" <<'PY'
from pathlib import Path
import sys, shutil
root, scratch = map(Path, sys.argv[1:])
source = scratch/'Sources/HeyMate'; source.mkdir(parents=True)
tests = scratch/'Tests/HeyMateTests'; tests.mkdir(parents=True)
(scratch/'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "HeyMateRoutines", platforms: [.macOS(.v14)],
    targets: [.target(name: "HeyMate", swiftSettings: [.defaultIsolation(MainActor.self)]),
              .testTarget(name: "HeyMateTests", dependencies: ["HeyMate"])],
    swiftLanguageModes: [.v5])
''')
for name in ['MateRoutine', 'MateRoutineScheduler', 'RoutinePhraseParser', 'SpokenFailure', 'MateHeartbeat', 'MateHeartbeatGoogleCalendar', 'MateHeartbeatGoogleTasks', 'MateHeartbeatGmail', 'MateRoutineStore', 'HeyMateDataDirectory', 'MainThread']:
    shutil.copy2(root/f'HeyMate/{name}.swift', source/f'{name}.swift')
shutil.copy2(root/'HeyMateTests/RoutineScheduleKindsTests.swift', tests/'RoutineScheduleKindsTests.swift')
shutil.copy2(root/'HeyMateTests/MateHeartbeatGoogleCalendarTests.swift', tests/'MateHeartbeatGoogleCalendarTests.swift')
shutil.copy2(root/'HeyMateTests/MateHeartbeatGoogleTasksTests.swift', tests/'MateHeartbeatGoogleTasksTests.swift')
shutil.copy2(root/'HeyMateTests/MateHeartbeatGmailTests.swift', tests/'MateHeartbeatGmailTests.swift')
wake_store = (root/'HeyMate/MateWakeStore.swift').read_text()
(source/'LossyArray.swift').write_text(wake_store.split('@MainActor\nfinal class FileMateWakeStore', 1)[0])
settings = (root/'HeyMate/MateAgentSettings.swift').read_text()
quiet_hours = settings.split('// MARK: - Quiet hours', 1)[1].split('// MARK: - Notifications', 1)[0]
(source/'MateQuietHours.swift').write_text('import Foundation\n' + quiet_hours)
# The brain ledger and Markdown import need app types, so Xcode checks those tests.
(source/'BrainUsageLimit.swift').write_text(
    (root/'HeyMate/BrainUsageLimit.swift').read_text().split('nonisolated struct BrainLimitLedger')[0])
s = (root/'HeyMateTests/MateParityTests.swift').read_text()
a = s.index('    @Test func ledgerPicksBackupOnlyWhileLimited()')
b = s.index('\n}\n\nstruct MateRoutineHistoryTests')
c = s.index('struct MateMarkdownTests')
d = s.index('struct MateRoutineRecoveryTests')
(tests/'MateParityTests.swift').write_text(s[:a] + s[b:c] + s[d:])
# Manager/store integration needs the app host; Xcode checks those tests.
# Run the unchanged parser, accounting, scheduler, editing and wake tests here.
s = (root/'HeyMateTests/MateRoutineTests.swift').read_text()
a = s.index('@MainActor\nstruct MateRoutineUpdateTests')
b = s.index('@MainActor\nprivate final class FakeRoutinePower')
s = s[:a] + s[b:]
# Chat history serialization uses the app's full chat model.
a = s.index('    @Test func routineIdentitySurvivesChatMessageRoundTrip()')
b = s.index('    @Test', a + 10)
(tests/'MateRoutineTests.swift').write_text(s[:a] + s[b:])
# Inbox, notifications and digest require the app host. The parser, persisted
# proposal, context and scheduler run against their production sources here.
s = (root/'HeyMateTests/MateHeartbeatTests.swift').read_text()
a = s.index('struct MateHeartbeatSurfaceTests')
b = s.index('@MainActor\nstruct MateHeartbeatSchedulerHookTests')
(tests/'MateHeartbeatTests.swift').write_text(s[:a] + s[b:])
# Prompt notes are independent from the rest of the harness declarations.
(source/'HarnessTurnNotes.swift').write_text(
    (root/'HeyMate/HarnessTurnNotes.swift').read_text().split('struct HarnessReplyChrome:')[0])
s = (root/'HeyMateTests/HarnessTurnNotesTests.swift').read_text()
a = s.index('    @MainActor @Test func jobTitlesUseTheTaskNotTheNotes()')
(tests/'HarnessTurnNotesTests.swift').write_text(s[:a] + '}\n')
PY
swift test --package-path "$ROUTINE_TEST_DIR"

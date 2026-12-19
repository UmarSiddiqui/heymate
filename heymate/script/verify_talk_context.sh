#!/bin/bash
# Production policy and shortcut checks. No GUI, accounts, audio devices or capture.
set -euo pipefail
cd "$(dirname "$0")/.."
probe_dir=$(mktemp -d "${TMPDIR:-/tmp}/heymate-talk-context.XXXXXX")
trap 'rm -rf "$probe_dir"' EXIT
xcrun swiftc -swift-version 6 -default-isolation MainActor -parse-as-library \
  HeyMate/SpokenText.swift HeyMate/VoiceRouter.swift HeyMate/AgentInvocation.swift \
  HeyMate/LocalVoiceAction.swift HeyMate/InstantCommand.swift HeyMate/SynthesizedInput.swift \
  HeyMate/SystemVolume.swift HeyMate/PushToTalkShortcut.swift \
  HeyMate/GlobalShortcutMonitor.swift HeyMate/SharedKeyboardTap.swift HeyMate/PassThroughEventTap.swift \
  HeyMate/HeyMateLog.swift HeyMate/SecretRedaction.swift HeyMate/InstalledApplications.swift HeyMate/HeyMateDataDirectory.swift \
  HeyMate/TalkContextPolicy.swift HeyMate/SpeechText.swift script/talk_context_probe.swift \
  -o "$probe_dir/probe"
"$probe_dir/probe"

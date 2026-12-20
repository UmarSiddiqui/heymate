//
//  GlobeKeySetting.swift
//  HeyMate
//
//  macOS's own job for the Fn (🌐) key: System Settings › Keyboard ›
//  "Press 🌐 key to". Anything but "Do Nothing" fires when a held Fn is let
//  go, so the emoji picker or an input-source switch would follow every
//  hold-Fn dictation. HeyMate only reads it and points the user there.
//

import AppKit
import Foundation

nonisolated enum GlobeKeySetting {
    /// `AppleFnUsageType` in com.apple.HIToolbox: 0 Do Nothing,
    /// 1 Change Input Source, 2 Show Emoji & Symbols, 3 Start Dictation.
    /// Unset means the system default, which is not Do Nothing.
    static var doesNothing: Bool {
        let value = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString)
        return (value as? NSNumber)?.intValue == 0
    }

    @MainActor
    static func openKeyboardSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}

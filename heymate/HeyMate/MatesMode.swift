//
//  MatesMode.swift
//  HeyMate
//
//  HeyMate is one agent. Talking and typing both reach HeyMate, and longer
//  work runs as HeyMate's own background tasks. Mates (extra agents with
//  their own names, chats and personalities) are an opt-in setting.
//

import Foundation

nonisolated enum MatesMode {
    /// Hosted tests share the app's preferences, so they keep their own key:
    /// whatever the person chose must not change what the tests see.
    static let preferenceKey = HeyMateDataDirectory.isUnitTestHost ? "matesEnabledInTests" : "matesEnabled"

    /// Whether extra agents are shown and HeyMate can hand them work. Read
    /// from preferences so prompts, tool lists and views agree everywhere.
    static var isEnabled: Bool {
        if let stored = UserDefaults.standard.object(forKey: preferenceKey) as? Bool { return stored }
        // Hosted unit tests exercise delegation unless a test opts out.
        return HeyMateDataDirectory.isUnitTestHost
    }

    /// First launch with this setting: anyone who already made a mate keeps
    /// seeing their mates. Everyone else starts with one HeyMate.
    static func resolveOnFirstLaunch(mates: [Mate]) {
        guard !HeyMateDataDirectory.isUnitTestHost,
              UserDefaults.standard.object(forKey: preferenceKey) == nil else { return }
        UserDefaults.standard.set(hasSpecialists(mates), forKey: preferenceKey)
    }

    static func hasSpecialists(_ mates: [Mate]) -> Bool {
        mates.contains { !$0.conductsOthers && !$0.archived }
    }

    /// Tools that only make sense when there are other agents to talk to.
    static let delegationToolNames: Set<String> = [
        "send_to_mate", "get_mate_status", "answer_request", "create_mate",
    ]

    static func allowsTool(named name: String) -> Bool {
        isEnabled || !delegationToolNames.contains(name)
    }
}

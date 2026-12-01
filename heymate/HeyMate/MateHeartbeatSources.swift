//
//  MateHeartbeatSources.swift
//  HeyMate
//
//  What a heartbeat knows about the person beyond the mate's own folder:
//  saved memory this mate may read and what the person recently asked it.
//  Kept apart from MateHeartbeat.swift, which builds without the app's
//  memory and chat models.
//

import Foundation

extension MateHeartbeatContext {
    /// Saved memory lines this mate may read, newest first. Ownership follows
    /// chat recall: another mate's private memory never appears.
    static func memoryLines(_ items: [MemoryItem], for mateID: UUID) -> [String] {
        MemoryContext.items(items, for: mateID)
            .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
            .map(\.text)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// The person's own messages to this mate in the last week, newest first.
    /// Delegated-task envelopes and hidden heartbeat sessions are left out.
    static func recentAsks(
        in chats: [ChatSession], mateID: UUID, defaultMateID: UUID?, excludingChats: Set<UUID>,
        now: Date, limit: Int = askLimit
    ) -> [String] {
        let since = now.addingTimeInterval(-askWindow)
        var seen = Set<String>()
        return chats
            .filter { ($0.mateID ?? defaultMateID) == mateID && !excludingChats.contains($0.id) }
            .flatMap(\.messages)
            .filter { $0.role == .user && !$0.isDelegatedTask && $0.createdAt > since && $0.createdAt <= now }
            .sorted { $0.createdAt > $1.createdAt }
            .compactMap { message -> String? in
                let line = MateHeartbeatText.oneLine(message.visibleText, limit: 200)
                guard !line.isEmpty, seen.insert(MateHeartbeatText.normalized(line)).inserted else { return nil }
                return line
            }
            .prefix(limit)
            .map { $0 }
    }
}

import Foundation
import Testing
@testable import HeyMate

struct MateHeartbeatSourcesTests {
    @Test func memoryLinesKeepOwnershipAndNewestFirst() {
        let ivy = UUID(), other = UUID()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let items = [
            MemoryItem(id: UUID(), kind: .preference, text: "Shared older", createdAt: base),
            MemoryItem(id: UUID(), kind: .projectFact, text: "Ivy newer", createdAt: base.addingTimeInterval(60), mateID: ivy),
            MemoryItem(id: UUID(), kind: .projectFact, text: "Other mate secret", createdAt: base.addingTimeInterval(120), mateID: other),
            MemoryItem(id: UUID(), kind: .sessionSummary, text: "Unowned summary", createdAt: base.addingTimeInterval(180)),
            MemoryItem(id: UUID(), kind: .preference, text: "   ", createdAt: base.addingTimeInterval(240), mateID: ivy)
        ]
        #expect(MateHeartbeatContext.memoryLines(items, for: ivy) == ["Ivy newer", "Shared older"])
    }

    @Test func recentAsksAreOwnUserMessagesFromThisWeek() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ivy = UUID(), other = UUID(), hidden = UUID()
        func message(_ role: ChatRole, _ text: String, ago: TimeInterval, task: String? = nil) -> ChatMessage {
            var message = ChatMessage(id: UUID(), role: role, text: text, createdAt: now.addingTimeInterval(-ago))
            message.taskSummary = task
            return message
        }
        func chat(_ mateID: UUID?, id: UUID = UUID(), _ messages: [ChatMessage]) -> ChatSession {
            var chat = ChatSession.empty(id: id)
            chat.mateID = mateID
            chat.messages = messages
            return chat
        }
        let chats = [
            chat(ivy, [message(.user, "Plan the Lisbon trip", ago: 3_600), message(.assistant, "Sure", ago: 3_500),
                       message(.user, "Too old", ago: 8 * 86_400), message(.user, "Delegated", ago: 60, task: "Do it")]),
            chat(nil, [message(.user, "Default mate ask", ago: 7_200), message(.user, "plan the  Lisbon trip!", ago: 100)]),
            chat(other, [message(.user, "Someone else's ask", ago: 60)]),
            chat(ivy, id: hidden, [message(.user, "Heartbeat session", ago: 30)])
        ]
        let asks = MateHeartbeatContext.recentAsks(in: chats, mateID: ivy, defaultMateID: ivy,
                                                   excludingChats: [hidden], now: now)
        #expect(asks == ["plan the Lisbon trip!", "Default mate ask"])
        #expect(MateHeartbeatContext.recentAsks(in: chats, mateID: ivy, defaultMateID: other,
                                                excludingChats: [hidden], now: now) == ["Plan the Lisbon trip"])
    }
}

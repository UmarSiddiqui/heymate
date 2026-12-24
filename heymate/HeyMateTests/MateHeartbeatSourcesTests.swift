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

    @Test func recentAsksSkipRoutinePromptsAndRepeatedAutomation() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ivy = UUID()
        var chat = ChatSession.empty()
        chat.mateID = ivy
        chat.messages = [
            ChatMessage(id: UUID(), role: .user, text: "Check my inbox and flag anything urgent", createdAt: now.addingTimeInterval(-60)),
            ChatMessage(id: UUID(), role: .user, text: "Run the QA ring fixture", createdAt: now.addingTimeInterval(-120)),
            ChatMessage(id: UUID(), role: .user, text: "Run the QA ring fixture", createdAt: now.addingTimeInterval(-180)),
            ChatMessage(id: UUID(), role: .user, text: "Run the QA ring fixture", createdAt: now.addingTimeInterval(-240)),
            ChatMessage(id: UUID(), role: .user, text: "Fix the Sacred Nepal checkout total", createdAt: now.addingTimeInterval(-300))
        ]
        let asks = MateHeartbeatContext.recentAsks(in: [chat], mateID: ivy, defaultMateID: ivy, excludingChats: [],
                                                   automatedTexts: ["check my inbox and flag anything urgent"], now: now)
        #expect(asks == ["Fix the Sacred Nepal checkout total"])
    }

    @Test func refreshOnTheDefaultMateReadsEveryMateAndSkipsTestPrompts() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let hub = UUID(), scout = UUID()
        func chat(_ mateID: UUID, _ texts: [(String, TimeInterval)]) -> ChatSession {
            var chat = ChatSession.empty()
            chat.mateID = mateID
            chat.messages = texts.map { ChatMessage(id: UUID(), role: .user, text: $0.0, createdAt: now.addingTimeInterval(-$0.1)) }
            return chat
        }
        let chats = [
            chat(hub, [("Synthetic QA fixture. Draw a ring", 60), ("Release HeyMate 1.0.104", 120)]),
            chat(scout, [("Plan Vietnam, 16 to 30 March 2027", 20 * 86_400), ("Check the drawing fixture outcome", 30)])
        ]
        let wide = MateHeartbeatContext.recentAsks(in: chats, mateID: hub, defaultMateID: hub, excludingChats: [],
                                                   allMates: [hub: "HeyMate", scout: "Trip Scout"],
                                                   window: 30 * 86_400, now: now)
        #expect(wide == ["Release HeyMate 1.0.104", "(to Trip Scout) Plan Vietnam, 16 to 30 March 2027"])
        #expect(MateHeartbeatContext.recentAsks(in: chats, mateID: hub, defaultMateID: hub, excludingChats: [], now: now)
                == ["Release HeyMate 1.0.104"])
        #expect(!MateHeartbeatContext.isTestPrompt("QAnon is not a test word, Qatar trip"))
    }

    @Test(arguments: ["Hi", "Yo what's going on?", "say hello in five words", "Why do cats purr? Answer in two sentences.",
                      "in one short sentence, why is the sky blue?", "what day is it? one short line."])
    func smallTalkIsNotSomethingToFollowUp(ask: String) {
        #expect(MateHeartbeatContext.isSmallTalk(ask))
    }

    @Test(arguments: ["Fix the Sacred Nepal checkout total", "Plan the Lisbon trip", "Default mate ask",
                      "Rewrite the three lines under the hero on sayheymate.com",
                      "Hey can you compare the two cruise options for Ha Long Bay and pick one"])
    func realAsksStay(ask: String) {
        #expect(!MateHeartbeatContext.isSmallTalk(ask))
    }
}


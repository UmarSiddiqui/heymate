import AppKit
import Foundation
import Testing
@testable import HeyMate

@MainActor
struct DayThreadTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let english = Locale(identifier: "en_US")

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0, year: Int = 2026, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func message(_ role: ChatRole, _ text: String, _ date: Date, runID: UUID? = nil) -> ChatMessage {
        var message = ChatMessage(id: UUID(), role: role, text: text, createdAt: date)
        message.taskRunID = runID
        return message
    }

    private func chat(_ messages: [ChatMessage]) -> ChatSession {
        var session = ChatSession.empty(id: UUID())
        session.messages = messages
        return session
    }

    @Test func aQuestionAndItsAnswerAreOneMoment() {
        let session = chat([message(.user, "why?", at(23, 9)), message(.assistant, "because", at(23, 9, 1))])
        let entries = DayThread.entries(in: [session], calendar: calendar)
        #expect(entries.count == 1)
        #expect(entries[0].you?.text == "why?")
        #expect(entries[0].me?.text == "because")
        #expect(entries[0].id == session.messages[0].id)
        #expect(entries[0].chatID == session.id)
    }

    @Test func chatsAreWovenTogetherByTime() {
        let morning = chat([message(.user, "one", at(23, 9)), message(.assistant, "a", at(23, 9, 1)),
                            message(.user, "three", at(23, 15))])
        let noon = chat([message(.user, "two", at(23, 12)), message(.assistant, "b", at(23, 12, 1))])
        let entries = DayThread.entries(in: [noon, morning], calendar: calendar)
        #expect(entries.map { $0.you?.text } == ["one", "two", "three"])
        #expect(entries[2].me == nil)
    }

    @Test func theOpenChatWinsOverItsSavedCopy() {
        var saved = chat([message(.user, "hi", at(23, 9))])
        var open = saved
        open.messages.append(message(.assistant, "hello", at(23, 9, 1)))
        saved.title = "older"
        let entries = DayThread.entries(in: [open, saved], calendar: calendar)
        #expect(entries.count == 1)
        #expect(entries[0].me?.text == "hello")
    }

    @Test func aJobReportingBackIsItsOwnMoment() {
        let runID = UUID()
        let session = chat([message(.user, "find flights", at(22, 20)), message(.assistant, "done", at(23, 7), runID: runID)])
        let entries = DayThread.entries(in: [session], calendar: calendar)
        #expect(entries.count == 2)
        #expect(entries[1].you == nil)
        #expect(DayThread.days(entries, calendar: calendar).map(\.id) == [at(22, 0), at(23, 0)])
    }

    @Test func anAnswerAfterMidnightLandsOnItsOwnDay() {
        let session = chat([message(.user, "still up?", at(22, 23, 59)), message(.assistant, "yes", at(23, 0, 1))])
        #expect(DayThread.days(DayThread.entries(in: [session], calendar: calendar), calendar: calendar).count == 2)
    }

    @Test func daysAreNamedTheWayPeopleSayThem() {
        let now = at(23, 14) // a wednesday
        #expect(DayThread.title(at(23, 0), now: now, calendar: calendar, locale: english) == "wednesday")
        #expect(DayThread.tabTitle(at(23, 1), now: now, calendar: calendar, locale: english) == "today")
        #expect(DayThread.title(at(17, 0), now: now, calendar: calendar, locale: english) == "thursday")
        // A week ago would be "wednesday" again.
        #expect(DayThread.title(at(16, 0), now: now, calendar: calendar, locale: english) == "december 16")
        #expect(DayThread.title(at(3, 0, year: 2025, month: 11), now: now, calendar: calendar, locale: english) == "november 3, 2025")
    }

    @Test func searchReadsBothSides() {
        let session = chat([message(.user, "book the café", at(23, 9)), message(.assistant, "Done, **Friday** at 7.", at(23, 9, 1)),
                            message(.user, "thanks", at(23, 10))])
        let entries = DayThread.entries(in: [session], calendar: calendar)
        #expect(DayThread.matching("CAFE", in: entries).count == 1)
        #expect(DayThread.matching("friday at", in: entries).count == 1)
        #expect(DayThread.matching("  ", in: entries).count == 2)
        #expect(DayThread.matching("tokyo", in: entries).isEmpty)
    }

    @Test func aLongReplyIsCutAroundTheMatch() {
        let text = String(repeating: "before ", count: 80) + "needle" + String(repeating: " after", count: 80)
        let excerpt = DayThread.excerpt(text, around: "NEEDLE")
        #expect(excerpt.contains("needle"))
        #expect(excerpt.hasPrefix("…") && excerpt.hasSuffix("…"))
        #expect(excerpt.count < 270)
        #expect(DayThread.excerpt("short", around: "x") == "short")
    }

    @Test func codeAndDrawingsGetTheDarkSheet() {
        #expect(DayThread.needsDarkSheet("```swift\nlet a = 1\n```"))
        #expect(!DayThread.needsDarkSheet("plain `words` with a list\n- one"))
    }

    @Test func aDrawnAnswerIsStillSaidInWords() {
        let drawing = "```reel\n{\"verdict\":\"a red car\",\"sub\":\"open wheels\"}\n```"
        let both = DayThread.answer(drawing + "\n\nIt is a red car.")
        #expect(both.words == "It is a red car." && both.drawings.count == 1)
        #expect(DayThread.answer(drawing).words.isEmpty)
        #expect(DayThread.answer("plain words").words == "plain words" && DayThread.answer("plain words").drawings.isEmpty)
    }

    @Test func theAnswerIsBigAndNeverTooSmallToRead() {
        #expect(DayThread.answerSize("yes.", isNewest: true) == 27)
        #expect(DayThread.answerSize("yes.", isNewest: false) == 22)
        #expect(DayThread.answerSize(String(repeating: "a", count: 600), isNewest: true) == 17)
        #expect(DayThread.answerSize("two things:\n- one", isNewest: true) == 17)
    }

    /// The chat's window used to grow by a title bar on every layout until it
    /// filled the screen.
    @Test func theChatWindowKeepsTheSizeItIsGiven() {
        let manager = CompanionManager()
        manager.currentChat = chat((0..<12).map { message($0.isMultiple(of: 2) ? .user : .assistant, "line \($0)\n\n- a\n- b\n- c", at(23, 9, $0)) })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 600),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = HeyMateDesktopWindowController.windowContent(
            DayChatView(companionManager: manager, clearsWindowButtons: true), size: CGSize(width: 1000, height: 600))
        for width in stride(from: 980.0, through: 600, by: -76) {
            window.setFrame(CGRect(x: 0, y: 0, width: width, height: 600), display: true)
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            #expect(window.frame.size == CGSize(width: width, height: 600))
        }
        window.contentView = nil
    }

    @Test func olderSavedMessagesStillLoad() throws {
        let old = message(.user, "hi", at(23, 9))
        #expect(old.spoken == nil)
        var spoken = old
        spoken.spoken = true
        #expect(try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(spoken)).spoken == true)
        #expect(try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(old)).spoken == nil)
    }
}

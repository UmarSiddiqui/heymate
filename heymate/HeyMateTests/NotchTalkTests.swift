import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import HeyMate

@MainActor
struct NotchTalkTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func message(_ role: ChatRole, _ text: String, secondsAgo: Double, runID: UUID? = nil) -> ChatMessage {
        var message = ChatMessage(id: UUID(), role: role, text: text, createdAt: now.addingTimeInterval(-secondsAgo))
        message.taskRunID = runID
        return message
    }

    private func run(_ status: AgentRunStatus, owner: AgentChatOwner? = nil, secondsAgo: Double = 0, action: String = "") -> AgentRun {
        var run = AgentRun.queued(id: UUID(), title: "Tokyo in March", prompt: "find flights",
                                  workspaceURL: URL(fileURLWithPath: "/tmp/tokyo"), executor: .claudeCode, origin: .sandbox,
                                  createdAt: now.addingTimeInterval(-secondsAgo), chatOwner: owner)
        run.status = status
        run.latestAction = action
        return run
    }

    // MARK: Words

    @Test func listeningShowsTheWordsAsTheyAreHeard() {
        #expect(NotchWords.talk(phase: .listening, heard: "", live: "", exchange: nil).big == "go on")
        let heard = NotchWords.talk(phase: .listening, heard: "why is this", live: "", exchange: nil)
        #expect(heard == NotchWords(small: "", big: "why is this"))
    }

    @Test func thinkingKeepsWhatWasAskedInSight() {
        let exchange = NotchExchange(question: message(.user, "why is this\nchart blank?", secondsAgo: 1), answer: nil)
        let typed = NotchWords.talk(phase: .thinking, heard: "", live: "", exchange: exchange)
        #expect(typed == NotchWords(small: "thinking", big: "why is this chart blank?"))
        // Spoken words count before they reach the chat.
        #expect(NotchWords.talk(phase: .thinking, heard: "and this one?", live: "", exchange: exchange).big == "and this one?")
    }

    @Test func theAnswerIsBigAndTheQuestionSmall() {
        let exchange = NotchExchange(question: message(.user, "why?", secondsAgo: 2),
                                     answer: message(.assistant, "It reads **column C**.", secondsAgo: 1))
        #expect(NotchWords.talk(phase: .resting, heard: "", live: "", exchange: exchange)
            == NotchWords(small: "why?", big: "It reads column C."))
        #expect(NotchWords.talk(phase: .answering, heard: "", live: "It reads", exchange: exchange).big == "It reads")
        #expect(NotchWords.talk(phase: .resting, heard: "", live: "", exchange: nil).big == NotchWords.greeting)
    }

    @Test func aStoppedAnswerSaysSoInsteadOfGreeting() {
        let exchange = NotchExchange(question: message(.user, "why?", secondsAgo: 2), answer: nil)
        #expect(NotchWords.talk(phase: .resting, heard: "", live: "", exchange: exchange)
            == NotchWords(small: "no answer yet", big: "why?"))
    }

    @Test func phasesFollowTheConversation() {
        #expect(NotchWords.phase(.listening(.talk), streaming: "") == .listening)
        #expect(NotchWords.phase(.thinking, streaming: "") == .thinking)
        #expect(NotchWords.phase(.thinking, streaming: "It") == .answering)
        #expect(NotchWords.phase(.speaking, streaming: "") == .answering)
        #expect(NotchWords.phase(.agentRunning(UUID()), streaming: "") == .resting)
    }

    @Test func longAnswersStepDownInSize() {
        #expect(NotchWords.size(for: "moved. there they are.") == 29)
        #expect(NotchWords.size(for: String(repeating: "a", count: 200)) < 29)
        #expect(NotchWords.size(for: String(repeating: "a", count: 900)) == 16)
    }

    // MARK: Exchange

    @Test func onlyARecentExchangeComesBackWithTheNotch() {
        let recent = [message(.user, "one", secondsAgo: 90), message(.assistant, "two", secondsAgo: 80)]
        #expect(NotchExchange.latest(in: recent, now: now)?.answer?.text == "two")
        let old = [message(.user, "one", secondsAgo: 4_000), message(.assistant, "two", secondsAgo: 3_900)]
        #expect(NotchExchange.latest(in: old, now: now) == nil)
        #expect(NotchExchange.latest(in: [], now: now) == nil)
    }

    @Test func aNewQuestionDoesNotShowThePreviousAnswer() {
        let messages = [message(.user, "one", secondsAgo: 9), message(.assistant, "two", secondsAgo: 8), message(.user, "three", secondsAgo: 1)]
        let exchange = NotchExchange.latest(in: messages, now: now)
        #expect(exchange?.question?.text == "three")
        #expect(exchange?.answer == nil)
    }

    @Test func aJobHangsUnderTheAnswerThatStartedIt() {
        let chat = UUID(), owner = AgentChatOwner(mateID: UUID(), chatID: chat)
        let started = run(.running, owner: owner, secondsAgo: 5)
        let earlier = run(.running, owner: owner, secondsAgo: 500)
        let elsewhere = run(.running, owner: AgentChatOwner(mateID: UUID(), chatID: UUID()), secondsAgo: 4)
        let exchange = NotchExchange(question: message(.user, "find flights", secondsAgo: 10), answer: message(.assistant, "on it.", secondsAgo: 4))
        #expect(exchange.run(in: [earlier, started, elsewhere], chatID: chat)?.id == started.id)
        #expect(exchange.run(in: [earlier, elsewhere], chatID: chat) == nil)
        let report = NotchExchange(question: nil, answer: message(.assistant, "found three", secondsAgo: 1, runID: earlier.id))
        #expect(report.run(in: [earlier, started], chatID: chat)?.id == earlier.id)
    }

    // MARK: Jobs

    @Test func stepsShowWhatHappenedAndWhatIsHappeningNow() {
        var job = run(.running, action: "Comparing fares")
        job.appendActivity(kind: .status, text: "Started")
        for step in ["Opened Google Flights", "Searched March", "Read 40 results", "Sorted by price", "Comparing fares"] {
            job.appendActivity(kind: .progress, text: step)
        }
        let steps = NotchJobStep.list(for: job)
        #expect(steps.map(\.text) == ["Searched March", "Read 40 results", "Sorted by price", "Comparing fares"])
        #expect(steps.map(\.isDone) == [true, true, true, false])
        #expect(NotchJobStep.marks(for: job) == 3)
    }

    @Test func aJobWithNoProgressStillSaysSomething() {
        #expect(NotchJobStep.list(for: run(.planning)).map(\.text) == ["making a plan"])
        #expect(NotchJobStep.marks(for: run(.planning)) == 0)
    }

    // MARK: Asks

    private func item(_ kind: MateInboxItem.Kind, secondsAgo: Double, resolved: Bool = false) -> MateInboxItem {
        MateInboxItem(id: UUID(), mateID: UUID(), mateName: "HeyMate", chatID: UUID(), createdAt: now.addingTimeInterval(-secondsAgo),
                      resolvedAt: resolved ? now : nil, resolutionSummary: nil, kind: kind)
    }

    @Test func onlyWhatNeedsThePersonIsAnAskOldestFirst() {
        let question = item(.question(prompt: "Which card?", defaultAnswer: nil, choices: []), secondsAgo: 50)
        let answered = item(.question(prompt: "Done?", defaultAnswer: nil, choices: []), secondsAgo: 90, resolved: true)
        let plan = run(.awaitingPlanApproval, secondsAgo: 100)
        let asks = NotchAsk.all(runs: [run(.running), plan, run(.succeeded)], inbox: [question, answered])
        #expect(asks.map(\.id) == [plan.id, question.id])
    }

    @Test func wordsCanAnswerQuestionsButNeverApproveWork() {
        #expect(!NotchAsk.run(run(.awaitingPlanApproval)).takesWords)
        #expect(!NotchAsk.run(run(.waitingForApproval)).takesWords)
        #expect(!NotchAsk.inbox(item(.signIn(site: "Gmail", urlString: nil, reason: "", profileID: nil), secondsAgo: 1)).takesWords)
        #expect(NotchAsk.inbox(item(.question(prompt: "Which?", defaultAnswer: nil, choices: []), secondsAgo: 1)).takesWords)
    }

    // MARK: Layout

    @Test func theWindowHangsFromTheNotchAndStaysOnScreen() {
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let frame = NotchTalkLayout.frame(notchMidX: 756, top: 982, visible: visible, height: 460, besideNotes: true)
        #expect(frame.maxY == 982)
        #expect(frame.midX == 756)
        #expect(frame.width == NotchTalkLayout.widthWithNotes)
        let panel = NotchTalkLayout.panelFrame(in: frame)
        #expect(panel.width == NotchTalkLayout.panelWidth && panel.midX == 756 && panel.maxY == 982)
        let tall = NotchTalkLayout.frame(notchMidX: 756, top: 982, visible: visible, height: 5_000, besideNotes: true)
        #expect(tall.minY >= visible.minY)
        #expect(NotchTalkLayout.notesFitBeside(screenWidth: 1512))
        #expect(!NotchTalkLayout.notesFitBeside(screenWidth: 1100))
    }

    @Test func paperGrowsOutOfTheFaceIntoTheSheet() {
        let page = CGRect(x: 0, y: 0, width: 640, height: 440)
        let disc = NotchSheetShape(amount: 0).sheet(in: page)
        #expect(disc.midX == page.midX && disc.width == disc.height && disc.width < NotchSheetShape.faceSize)
        #expect(abs(disc.midY - (NotchSheetShape.faceTop + NotchSheetShape.faceSize / 2)) < 0.01)
        #expect(NotchSheetShape(amount: 1).sheet(in: page) == CGRect(x: 12, y: 10, width: 616, height: 430))
        // The spring swings about 1% past both ends: never inside out, never off the panel.
        #expect(NotchSheetShape(amount: -0.3).sheet(in: page).width >= 0)
        #expect(NotchSheetShape(amount: 1.02).sheet(in: page).width <= page.width)
    }

    @Test func pagesWaitOnTheSideTheirTabIsOn() {
        #expect(NotchMorph.offset(of: .chat, from: .chat) == 0)
        #expect(NotchMorph.offset(of: .usage, from: .chat) > 0)
        #expect(NotchMorph.offset(of: .talk, from: .chat) < 0)
    }

    /// Both pages used to be stacked while they swapped, so the notch shot
    /// taller and snapped back on every tab.
    @Test func swappingPagesNeverStacksThem() async throws {
        let manager = CompanionManager()
        let state = NotchHomeState()
        state.page = .usage
        var heights: [CGFloat] = []
        let host = NSHostingView(rootView: NotchTalkHome(companionManager: manager, state: state, topInset: 38,
                                                         onContentHeight: { heights.append($0) }))
        host.sizingOptions = []
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let usage = try #require(heights.last)
        for page in [NotchHomeState.Page.chat, .usage, .chat] {
            state.page = page
            try await Task.sleep(for: .milliseconds(300))
            window.layoutIfNeeded()
        }
        let chat = try #require(heights.last)
        #expect(chat == usage + 50)
        #expect(heights.allSatisfy { $0 >= usage && $0 <= chat })
        window.contentView = nil
    }

    @Test func theFaceWidensTheRestingNotchWithoutMovingIt() {
        let hardware = CGRect(x: 665, y: 950, width: 185, height: 32)
        let resting = NotchLayoutMath.compactSurfaceFrame(hardware: hardware, showsStatus: false, usageProviderCount: 0, showsFace: true)
        #expect(resting.width == hardware.width + NotchLayoutMath.compactFaceWidthBonus)
        #expect(resting.midX == hardware.midX && resting.height == hardware.height)
        let voice = NotchLayoutMath.compactSurfaceFrame(hardware: hardware, showsStatus: true, usageProviderCount: 0, voiceOnly: true, showsFace: true)
        #expect(voice == resting)
    }

    @Test func thePillCountsWhatWaitsAndNeedsWordsOnlyForResults() {
        let model = NotchPillModel()
        model.showsFace = true
        #expect(!model.showsStatusText && model.wantsWidenedFrame)
        model.agentStatus = .init(id: UUID(), title: "Tokyo", action: "Searching", phase: .working, hue: 0, createdAt: now)
        #expect(!model.showsStatusText)
        model.agentStatus = .init(id: UUID(), title: "Tokyo", action: "", phase: .succeeded, hue: 0, createdAt: now)
        #expect(model.showsStatusText)
    }
}

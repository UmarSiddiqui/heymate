import Foundation
import Testing
@testable import HeyMate

struct NotchJobDeckTests {
    private let mate = UUID()
    private let now = Date()

    private func item(_ kind: MateInboxItem.Kind, ago: TimeInterval) -> MateInboxItem {
        MateInboxItem(id: UUID(), mateID: mate, mateName: "Ivy", chatID: UUID(), createdAt: now.addingTimeInterval(-ago),
                      resolvedAt: nil, resolutionSummary: nil, kind: kind)
    }

    private func idea(ago: TimeInterval) -> MateInboxItem {
        let proposal = MateHeartbeatProposal(id: UUID(), title: "I'll tidy the release notes", whyNow: "why", prompt: "go",
                                             needsApproval: nil, createdAt: now, expiresAt: now.addingTimeInterval(3600))
        return item(.proposal(proposal), ago: ago)
    }

    private func work(_ state: MateInboxWork.State, ago: TimeInterval, background: Bool = true) -> MateInboxWork {
        var work = MateInboxWork(id: UUID(), mateID: mate, chatID: UUID(), mateName: "Ivy", title: "Checked the build",
                                 background: background)
        work.state = state
        work.result = "All **green**."
        work.updatedAt = now.addingTimeInterval(-ago)
        return work
    }

    @Test func needsYouComesFirstThenDoneThenIdeas() {
        let items = [idea(ago: 1), item(.question(prompt: "Which region?", defaultAnswer: nil, choices: ["EU", "US"]), ago: 50),
                     item(.routineFailed(routineID: UUID(), summary: "Gmail sign-in expired"), ago: 10)]
        let jobs = NotchJob.jobs(items: items, work: [work(.resultReady, ago: 5)], activeMates: [mate], seenDone: [], now: now)
        #expect(jobs.map(\.kind) == [.stopped, .question, .done, .idea])
        #expect(jobs[1].choices == ["EU", "US"])
        #expect(jobs[2].body == "All green.")
        #expect(NotchJob.headline(jobs) == "4 things from your mates · 2 need you")
    }

    @Test func doneWorkLeavesWhenSeenOrOld() {
        let fresh = work(.resultReady, ago: 60)
        let old = work(.resultReady, ago: NotchJob.doneWindow + 60)
        let foreground = work(.resultReady, ago: 60, background: false)
        #expect(NotchJob.jobs(items: [], work: [fresh, old, foreground], activeMates: [mate], seenDone: [], now: now).count == 1)
        #expect(NotchJob.jobs(items: [], work: [fresh], activeMates: [mate], seenDone: [fresh.id.uuidString], now: now).isEmpty)
    }

    @Test func archivedMatesAndResolvedItemsStayOff() {
        var resolved = item(.question(prompt: "Done?", defaultAnswer: nil, choices: []), ago: 1)
        resolved.resolvedAt = now
        #expect(NotchJob.jobs(items: [resolved, idea(ago: 2)], work: [], activeMates: [UUID()], seenDone: [], now: now).isEmpty)
        #expect(NotchJob.headline([]) == "Nothing waiting on you.")
    }

    @Test func neighboursTiltAwayAndFade() {
        #expect(NotchJobPlacement.at(offset: 0) == NotchJobPlacement())
        #expect(NotchJobPlacement.at(offset: -1).x == -318)
        #expect(NotchJobPlacement.at(offset: 2).rotation == 9)
        #expect(NotchJobPlacement.at(offset: 3).opacity == 0)
    }
}

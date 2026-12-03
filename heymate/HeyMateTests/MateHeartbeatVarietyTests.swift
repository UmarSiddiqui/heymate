import Foundation
import Testing
@testable import HeyMate

struct MateHeartbeatVarietyTests {
    private static func draft(_ title: String, topic: String? = nil, source: String? = nil) -> MateHeartbeatParser.Draft {
        MateHeartbeatParser.Draft(title: title, whyNow: "why", prompt: "do it", needsApproval: nil, source: source, topic: topic)
    }

    /// The hand from a real Refresh: one Missive view pulled five of six cards onto itself.
    @Test func oneLoudSourceGetsOneCardPerTopicAndTwoAtMost() {
        let missive = "Refresh: Missive · Incorrect Price - All · AB Web"
        let hand = [
            Self.draft("Identify what triggered SecurityAgentHelper", source: "13:21 Refresh: SecurityAgentHelper"),
            Self.draft("Find what's blocking older Incorrect Price cases in Missive", source: missive),
            Self.draft("Build a price-evidence handoff from Missive's Incorrect Price threads", source: missive),
            Self.draft("Draft replies for the Incorrect Price cases ready to answer", source: missive),
            Self.draft("Spot repeat pricing discrepancies in Missive's Incorrect Price view", source: missive),
            Self.draft("Triage today's Incorrect Price threads in Missive", source: missive),
        ]
        let kept = MateHeartbeatVariety.select(hand, open: [], limit: 6)
        #expect(kept.count == 2)
        #expect(kept.map(\.title).first == hand[0].title)
        #expect(kept.filter { $0.source == missive }.count == 1)
    }

    @Test func modelTopicsCollapseDifferentAngles() {
        let hand = [
            Self.draft("I'll chase the 3 oldest Incorrect Price cases", topic: "missive incorrect price"),
            Self.draft("I'll write a pricing evidence pack for the AB Web team", topic: "Missive incorrect-price"),
            Self.draft("I'll write HeyMate's Show HN post from 40 front-page launches", topic: "heymate launch"),
            Self.draft("I'll draft Momo Tycoon's App Store listing from 20 hit tycoons", topic: "momo tycoon listing"),
        ]
        let kept = MateHeartbeatVariety.select(hand, open: [], limit: 6)
        #expect(kept.map(\.topic) == ["missive incorrect price", "heymate launch", "momo tycoon listing"])
    }

    @Test func distinctWorkOnOneProjectStays() {
        let hand = [
            Self.draft("I'll read HeyMate 1.0.103's 4 failed checks and call ship or hold"),
            Self.draft("I'll draft HeyMate's early users a Gmail update on today's 2 releases"),
            Self.draft("I'll make your LinkedIn sell HeyMate, modelled on 15 indie Mac makers"),
        ]
        #expect(MateHeartbeatVariety.select(hand, open: [], limit: 6).count == 3)
    }

    @Test func openProposalsFromOtherMatesBlockRepeatsAndCountTowardTheSource() {
        let open = MateHeartbeatProposal(
            id: UUID(), title: "Triage today's Incorrect Price threads in Missive", whyNow: "w", prompt: "p",
            needsApproval: nil, createdAt: Date(), expiresAt: Date().addingTimeInterval(60),
            source: "Missive · Incorrect Price"
        )
        let hand = [
            Self.draft("Find what's blocking older Incorrect Price threads in Missive", source: "Missive · Incorrect Price"),
            Self.draft("I'll summarise the Vercel deploy that failed this morning", source: "Gmail · Vercel"),
        ]
        let kept = MateHeartbeatVariety.select(hand, open: [open], limit: 6)
        #expect(kept.map(\.source) == ["Gmail · Vercel"])
        #expect(MateHeartbeatVariety.select(hand, open: [], limit: 1).count == 1)
    }

    @Test func parserKeepsEffortReadsAndTopicAndIgnoresBadValues() throws {
        let reply = """
        {"proposals": [
          {"title": "I'll read 6 check runs and call ship or hold", "why_now": "4 checks failed", "prompt": "Goal: ...",
           "minutes": 7, "reads": ["GitHub · 6 check runs", "Vercel · 1 deploy log"], "topic": "heymate release"},
          {"title": "I'll draft the update", "why_now": "shipped", "prompt": "Goal: ...",
           "minutes": true, "reads": "GitHub", "topic": ""}
        ]}
        """
        let drafts = try #require(MateHeartbeatParser.parse(reply))
        #expect(drafts[0].minutes == 7 && drafts[0].reads?.count == 2 && drafts[0].topic == "heymate release")
        #expect(drafts[1].minutes == nil && drafts[1].reads == nil && drafts[1].topic == nil)
    }

    @Test func effortLineNamesAppsAndTime() {
        var proposal = MateHeartbeatProposal(
            id: UUID(), title: "t", whyNow: "w", prompt: "p", needsApproval: nil,
            createdAt: Date(), expiresAt: Date()
        )
        #expect(proposal.effortLine == nil)
        proposal.reads = ["GitHub · 6 check runs", "Vercel · 1 deploy log", "github · 1 repo"]
        proposal.minutes = 7
        #expect(proposal.effortLine == "GitHub, Vercel · about 7 min")
    }

    @Test func systemWindowsAreNeverReadAsTheScreen() {
        #expect(MateHeartbeatContext.isSystemWindow(bundleID: "com.apple.SecurityAgent", name: "SecurityAgentHelper"))
        #expect(MateHeartbeatContext.isSystemWindow(bundleID: "com.apple.loginwindow", name: nil))
        #expect(!MateHeartbeatContext.isSystemWindow(bundleID: "com.missiveapp.osx", name: "Missive"))
    }
}

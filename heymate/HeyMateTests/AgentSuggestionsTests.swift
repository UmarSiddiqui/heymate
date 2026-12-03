import Foundation
import Testing
@testable import HeyMate

struct AgentSuggestionsTests {
    private static func signals(
        integrations: [String] = [],
        memories: [String] = [],
        jobs: [String] = [],
        names: [String] = []
    ) -> AgentSuggestionSignals {
        AgentSuggestionSignals(integrations: integrations, memories: memories, existingJobs: jobs, existingNames: names)
    }

    @Test func connectedAppsLeadTheBuiltIns() {
        let ranked = AgentSuggester.ranked(AgentRecipeCatalog.all, signals: Self.signals(integrations: ["GitHub", "Gmail"]))
        #expect(Array(ranked.prefix(3).map(\.name)) == ["Day Brief", "Inbox Scout", "Developer"])
        // No signals keeps the catalog order.
        #expect(AgentSuggester.ranked(AgentRecipeCatalog.all, signals: Self.signals()) == AgentRecipeCatalog.all)
    }

    @Test func memoriesNudgeTheOrder() {
        let ranked = AgentSuggester.ranked(
            AgentRecipeCatalog.all,
            signals: Self.signals(memories: ["Working on a LinkedIn launch post for the new website"])
        )
        #expect(ranked.first?.name == "Marketing Partner" || ranked.first?.name == "LinkedIn Manager")
    }

    @Test func parsesTailoredAgentsAndCleansThem() {
        let reply = """
        Here you go:
        ```json
        [
          {"match_key": "Slack!", "name": "Channel Keeper", "role": "Catch up on Slack and draft replies",
           "outcome": "A short catch-up of what needs you", "symbol": "not.a.real.symbol.xyz",
           "personality": "Brief.", "how_it_works": ["Lead with mentions", "Draft, never send", "One screen"],
           "asks_first": ["Posting a message"], "first_task": "Catch me up on Slack.",
           "integrations": ["Slack"], "runs": "weekdayMornings", "routine_task": "",
           "wake": "nope", "wake_task": "ignored"},
          {"name": "", "role": "No name, dropped"},
          {"match_key": "slack", "name": "Dup", "role": "Same kind of work, dropped"},
          {"match_key": "invoices", "name": "Ledger", "role": "File invoices", "symbol": "doc.text",
           "runs": "everyHour", "routine_task": "File new invoices.", "wake": "downloadedFile", "wake_task": "File it."}
        ]
        ```
        """
        let recipes = AgentSuggester.parse(reply, existingNames: ["Ledger"])
        #expect(recipes.map(\.id) == ["slack", "invoices"])
        let slack = recipes[0]
        #expect(slack.tailored)
        #expect(slack.symbolName == AgentSuggester.fallbackSymbol)
        #expect(slack.runs == .weekdayMornings && slack.routineTask == "Catch me up on Slack.")
        #expect(slack.wake == nil && slack.wakeTask.isEmpty)
        let ledger = recipes[1]
        #expect(ledger.name == "Ledger 2")
        #expect(ledger.symbolName == "doc.text")
        #expect(ledger.wake == .downloadedFile && ledger.wakeTask == "File it.")
        #expect(AgentSuggester.parse("no json here", existingNames: []).isEmpty)
    }

    @Test func tailoredComeFirstWithoutRepeatsOrExistingWork() {
        let reply = """
        [{"match_key": "inbox", "name": "Mail Mole", "role": "Triage Gmail"},
         {"match_key": "notion", "name": "Page Keeper", "role": "Tidy Notion pages"},
         {"match_key": "standup", "name": "Standup", "role": "Write the standup"}]
        """
        let tailored = AgentSuggester.parse(reply, existingNames: [])
        let signals = Self.signals(integrations: ["Gmail"], jobs: ["Post the daily standup"], names: ["Page Keeper"])
        let merged = AgentSuggester.merged(
            tailored: tailored,
            catalog: AgentRecipeCatalog.offers(existingJobs: signals.existingJobs),
            signals: signals
        )
        #expect(merged.first?.name == "Mail Mole")
        #expect(!merged.contains { $0.name == "Page Keeper" || $0.name == "Standup" || $0.name == "Inbox Scout" })
        #expect(merged.count == AgentSuggester.maxShown)
        #expect(Set(merged.map(\.id)).count == merged.count)
        // Without tailored picks every fitting built-in is still offered.
        let plain = AgentSuggester.merged(tailored: [], catalog: AgentRecipeCatalog.all, signals: signals)
        #expect(plain.count == AgentRecipeCatalog.all.count)
    }

    @Test func signatureIgnoresExistingAgents() {
        let a = Self.signals(integrations: ["Gmail", "Slack"], memories: ["x"], jobs: ["one"])
        let b = Self.signals(integrations: ["Slack", "Gmail"], memories: ["x"], jobs: ["two"])
        #expect(a.signature == b.signature)
        #expect(a.signature != Self.signals(integrations: ["Gmail"], memories: ["x"]).signature)
    }
}

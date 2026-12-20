//
//  ConnectorWaitTests.swift
//  HeyMateTests
//

import Testing
@testable import HeyMate

struct ConnectorWaitTests {
    /// 2026-12-20: "say hi" after launch waited 70 s for a Composio tools/list
    /// that timed out and was retried; a drawing question needs no app tools.
    @Test func aQuestionNamingNoAppWaitsOnlyAMoment() {
        #expect(ConnectorWait.limit(for: "Draw a 3D steam train.") == 2)
        #expect(ConnectorWait.limit(for: "what is this error on my screen?") == 2)
    }

    @Test func aQuestionForAnAppWaitsForItsTools() {
        #expect(ConnectorWait.limit(for: "how many emails did I get today?") == nil)
        #expect(ConnectorWait.limit(for: "what's on my calendar tomorrow") == nil)
        #expect(ConnectorWait.limit(for: "check hubspot for the deal", connectedNames: ["hubspot"]) == nil)
    }
}

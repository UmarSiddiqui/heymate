import Foundation
import Testing
@testable import HeyMate

struct ComposioAccountRoutingTests {
    private let name = "mcp__composio__COMPOSIO_MULTI_EXECUTE_TOOL"
    private let pinned = ["gmail": ["ca_p", "ca_w"]]
    private let selected = ["gmail": ComposioConnectionRecord(toolkitSlug: "gmail", connectedAccountID: "ca_p", displayName: "Gmail")]
    private let inventory = ["gmail": [
        ComposioConnectedAccountSummary(connectedAccountID: "ca_p", toolkitSlug: "gmail", displayName: "personal@example.test"),
        ComposioConnectedAccountSummary(connectedAccountID: "ca_w", toolkitSlug: "gmail", displayName: "work@example.test")
    ]]

    @Test func rejectsAmbiguousWriteAndPinsNamedAccountBeforeApproval() throws {
        let labels = ["ca_p": "Personal", "ca_w": "Work"]
        #expect(throws: ComposioAccountRouting.SelectionError.self) {
            try ComposioAccountRouting.bind(toolName: name, arguments: ["tools": [["tool_slug": "GMAIL_SEND_EMAIL"]]],
                pinned: pinned, defaults: selected, inventory: inventory, labels: labels)
        }
        let call = try ComposioAccountRouting.bind(toolName: name,
            arguments: ["tools": [["tool_slug": "GMAIL_SEND_EMAIL", "account": "work"]]],
            pinned: pinned, defaults: selected, inventory: inventory, labels: labels)
        #expect((call.arguments["tools"] as? [[String: Any]])?.first?["account"] as? String == "ca_w")
        #expect(call.actions == ["Gmail (Work): Send email"])
        #expect(call.requiresAccountConfirmation)
        let result = try #require(JSONSerialization.jsonObject(with: Data(call.annotate(#"{"successful":true,"data":{"id":"sample"}}"#).utf8)) as? [String: Any])
        #expect(result["heymate_accounts"] as? [String] == ["Gmail (Work)"])
        #expect(result["heymate_account_by_action"] as? [String: String] == ["1": "Gmail (Work)"])
        #expect((result["data"] as? [String: String])?["id"] == "sample")
        let list = try #require(JSONSerialization.jsonObject(with: Data(call.annotate(#"[{"id":"sample"}]"#).utf8)) as? [String: Any])
        #expect(list["results"] as? [[String: String]] == [["id": "sample"]])
    }

    @Test func readUsesDefaultAndRejectsAnUnpinnedExplicitAccount() throws {
        let arguments = ["tools": [["tool_slug": "GMAIL_LIST_MESSAGES"]]]
        let call = try ComposioAccountRouting.bind(toolName: name, arguments: arguments,
            pinned: pinned, defaults: selected, inventory: inventory, labels: [:])
        #expect(call.accounts.first?.id == "ca_p")
        #expect(!call.requiresAccountConfirmation)
        #expect(throws: ComposioAccountRouting.SelectionError.self) {
            try ComposioAccountRouting.bind(toolName: name,
                arguments: ["tools": [["tool_slug": "GMAIL_LIST_MESSAGES", "account": "ca_foreign"]]],
                pinned: pinned, defaults: selected, inventory: inventory, labels: [:])
        }
    }

    @Test func routerEnablesExplicitSelectionForMultiplePins() throws {
        let request = try ComposioProvisioner.makeRequest(apiKey: "fixture", userID: "fixture", connectedAccounts: pinned)
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["connected_accounts"] as? [String: [String]] == pinned)
        #expect((json["multi_account"] as? [String: Any])?["require_explicit_selection"] as? Bool == true)
    }

    @Test func calendarAccountIsBoundWithoutDroppingGmailOrOtherActions() throws {
        let gmail = ["tool_slug": "GMAIL_LIST_MESSAGES"]
        let calendar = ["tool_slug": "GOOGLECALENDAR_CREATE_EVENT", "account": "Work"]
        let other = ["tool_slug": "GITHUB_LIST_ISSUES"]
        let defaults = selected.merging(["googlecalendar": .init(toolkitSlug: "googlecalendar",
            connectedAccountID: "ca_cal_default", displayName: "Google Calendar")]) { existing, _ in existing }
        let accounts = pinned.merging(["googlecalendar": ["ca_cal_default", "ca_cal_work"]]) { existing, _ in existing }
        let call = try ComposioAccountRouting.bind(toolName: name,
            arguments: ["tools": [gmail, calendar, other]], pinned: accounts, defaults: defaults,
            inventory: inventory, labels: ["ca_cal_work": "Work"])
        #expect(call.accounts.map(\.id) == ["ca_p", "ca_cal_work"])
        #expect(call.actions[1] == "Google Calendar (Work): Create event")
        #expect((call.arguments["tools"] as? [[String: String]])?.last == other)
    }

    @Test func legacyDefaultSurvivesMigrationAndAlternateChangesSessionScope() throws {
        let suite = "ComposioRoutingTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(selected), forKey: ComposioConnectionsRuntime.recordsPreferenceKey)
        #expect(ComposioAgentAttachment.connectedAccounts(userDefaults: defaults) == ["gmail": ["ca_p"]])
        defaults.set(try JSONEncoder().encode(inventory), forKey: ComposioConnectionsRuntime.accountInventoryKey)
        #expect(ComposioAgentAttachment.connectedAccounts(userDefaults: defaults) == pinned)
        #expect(ComposioAgentAttachment.connectedScope(userDefaults: defaults) == ["gmail:ca_p", "gmail:ca_w"])
    }

    @MainActor @Test func disconnectOnlyDeletesTheRequestedAccount() async throws {
        let suite = "ComposioDisconnectTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(try JSONEncoder().encode(selected), forKey: ComposioConnectionsRuntime.recordsPreferenceKey)
        defaults.set(try JSONEncoder().encode(inventory), forKey: ComposioConnectionsRuntime.accountInventoryKey)
        let broker = ComposioAuthBroker { request in
            let url = try #require(request.url)
            #expect(request.httpMethod == "DELETE")
            #expect(url.lastPathComponent == "ca_w")
            return (Data(), try #require(HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)))
        }
        let runtime = ComposioConnectionsRuntime(broker: broker, userDefaults: defaults, readAPIKey: { "fixture" })
        let work = try #require(runtime.availableAccounts["gmail"]?.last)
        runtime.setLabel("Work", for: work)
        #expect(runtime.label(for: work) == "Work")
        await runtime.disconnect("gmail", accountID: "ca_w")
        #expect(runtime.state(for: "gmail").isConnected)
        #expect(runtime.records["gmail"]?.connectedAccountID == "ca_p")
        #expect(runtime.availableAccounts["gmail"]?.map(\.connectedAccountID) == ["ca_p"])
        #expect(ComposioAgentAttachment.connectedAccounts(userDefaults: defaults) == ["gmail": ["ca_p"]])
        #expect(runtime.accountLabels["ca_w"] == nil)
    }

    @MainActor @Test func stoppingSignInKeepsLateResultsFromReplacingARetry() async throws {
        let suite = "ComposioSignInStopTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = SuspendedSignIn()
        let runtime = ComposioConnectionsRuntime(
            broker: ComposioAuthBroker { try await server.reply(to: $0) },
            userDefaults: defaults, readAPIKey: { "fixture" }
        )
        let toolkit = ComposioToolkit.logoOnly(slug: "google_search_console", name: "Google Search Console")
        var connectedCount = 0
        let first = Task { await runtime.connect(toolkit, onConnected: { connectedCount += 1 }) }
        defer { Task { await server.release() } }
        for _ in 0..<100 {
            if await server.hasPendingReply { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await server.hasPendingReply)
        #expect(runtime.canStopWaitingForSignIn(toolkit.slug))
        #expect(runtime.signInStage(for: toolkit.slug) == .confirming)
        #expect(runtime.stopWaitingForSignIn(toolkit.slug))
        #expect(!runtime.canStopWaitingForSignIn(toolkit.slug))
        #expect(runtime.signInStage(for: toolkit.slug) == nil)
        #expect(runtime.records[toolkit.slug] == nil)
        guard case .needsAttention = runtime.state(for: toolkit.slug) else {
            Issue.record("Stopped sign-in must offer retry")
            return
        }

        await runtime.connect(toolkit, onConnected: { connectedCount += 1 })
        await server.release()
        await first.value
        #expect(runtime.state(for: toolkit.slug) == .connected)
        #expect(runtime.records[toolkit.slug]?.connectedAccountID == "ca_retry")
        #expect(connectedCount == 1)
    }

    @MainActor @Test(arguments: [true, false])
    func preparingDoesNotClaimTheBrowserIsOpen(openSucceeds: Bool) async throws {
        let suite = "ComposioSignInOpenerTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = SuspendedSignIn(suspendedEndpoint: "link", includesRedirect: true)
        var opened: [URL] = []
        let runtime = ComposioConnectionsRuntime(
            broker: ComposioAuthBroker { try await server.reply(to: $0) },
            userDefaults: defaults, readAPIKey: { "fixture" }, openSignInPage: { url in
                opened.append(url)
                return openSucceeds
            }
        )
        let toolkit = ComposioToolkit.logoOnly(slug: "google_search_console", name: "Google Search Console")
        let signIn = Task { await runtime.connect(toolkit) }
        defer { Task { await server.release() } }
        for _ in 0..<100 {
            if await server.hasPendingReply { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await server.hasPendingReply)
        #expect(runtime.signInStage(for: toolkit.slug) == .preparing)
        #expect(opened.isEmpty)
        await server.release()
        await signIn.value
        #expect(opened.map(\.absoluteString) == ["https://example.test/sign-in"])
        #expect(runtime.signInStage(for: toolkit.slug) == nil)
        if openSucceeds {
            #expect(runtime.state(for: toolkit.slug) == .connected)
        } else {
            #expect(runtime.records[toolkit.slug] == nil)
            #expect(runtime.state(for: toolkit.slug) == .needsAttention(
                reason: ComposioAuthError.couldNotOpenSignInPage.localizedDescription))
        }
    }

    @MainActor @Test func exposesBrowserStageUntilWaitingStops() async throws {
        let suite = "ComposioSignInBrowserStageTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = SuspendedSignIn(includesRedirect: true)
        let runtime = ComposioConnectionsRuntime(
            broker: ComposioAuthBroker { try await server.reply(to: $0) },
            userDefaults: defaults, readAPIKey: { "fixture" }, openSignInPage: { _ in true }
        )
        let toolkit = ComposioToolkit.logoOnly(slug: "google_search_console", name: "Google Search Console")
        let signIn = Task { await runtime.connect(toolkit) }
        defer { Task { await server.release() } }
        for _ in 0..<100 {
            if await server.hasPendingReply { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await server.hasPendingReply)
        #expect(runtime.signInStage(for: toolkit.slug) == .waitingInBrowser)
        #expect(runtime.stopWaitingForSignIn(toolkit.slug))
        #expect(runtime.signInStage(for: toolkit.slug) == nil)
        await server.release()
        await signIn.value
        #expect(runtime.state(for: toolkit.slug) == .needsAttention(
            reason: String(localized: "Stopped waiting. Close the sign-in tab to cancel in your browser.")))
    }

    @MainActor @Test func confirmedSignInIsReportedBeforeInventoryRefreshCompletes() async throws {
        let suite = "ComposioSignInConfirmationTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = SuspendedSignIn(suspendedEndpoint: "connected_accounts")
        let runtime = ComposioConnectionsRuntime(
            broker: ComposioAuthBroker { try await server.reply(to: $0) },
            userDefaults: defaults, readAPIKey: { "fixture" }
        )
        let toolkit = ComposioToolkit.logoOnly(slug: "google_search_console", name: "Google Search Console")
        var confirmedAccount: String?
        let signIn = Task {
            await runtime.connect(toolkit, onConnected: {
                confirmedAccount = runtime.records[toolkit.slug]?.connectedAccountID
            })
        }
        defer { Task { await server.release() } }
        for _ in 0..<100 {
            if await server.hasPendingReply { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await server.hasPendingReply)
        #expect(runtime.state(for: toolkit.slug) == .connected)
        #expect(confirmedAccount == "ca_first")
        await server.release()
        await signIn.value
    }
}

private actor SuspendedSignIn {
    private let suspendedEndpoint: String
    private let includesRedirect: Bool
    private var linkCount = 0
    private var pendingReply: CheckedContinuation<Void, Never>?
    private var released = false
    var hasPendingReply: Bool { pendingReply != nil }

    init(suspendedEndpoint: String = "ca_first", includesRedirect: Bool = false) {
        self.suspendedEndpoint = suspendedEndpoint
        self.includesRedirect = includesRedirect
    }

    func release() {
        released = true
        pendingReply?.resume()
        pendingReply = nil
    }

    func reply(to request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        if url.lastPathComponent == suspendedEndpoint, !released {
            await withCheckedContinuation { pendingReply = $0 }
        }
        let body: String
        switch url.lastPathComponent {
        case "auth_configs":
            body = #"{"id":"ac_fixture"}"#
        case "link":
            linkCount += 1
            if includesRedirect {
                body = #"{"id":"ca_first","redirect_url":"https://example.test/sign-in"}"#
            } else {
                body = linkCount == 1 ? #"{"id":"ca_first"}"# : #"{"id":"ca_retry"}"#
            }
        case "ca_first", "ca_retry":
            body = #"{"status":"ACTIVE"}"#
        case "connected_accounts":
            body = #"{"items":[]}"#
        default:
            Issue.record("Unexpected sign-in request: \(url.path)")
            body = "{}"
        }
        return (Data(body.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }
}

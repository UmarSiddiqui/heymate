import Foundation
import Testing
@testable import HeyMate

@Suite("Contextual connector suggestion")
struct ContextualConnectorSuggestionTests {
    @Test("YouTube host and subdomains map to one toolkit")
    func youtubeMapping() {
        #expect(ContextualConnectorSuggestionMonitor.suggestion(for: URL(string: "https://youtube.com/watch?v=1")!)?.toolkitSlug == "youtube")
        #expect(ContextualConnectorSuggestionMonitor.suggestion(for: URL(string: "https://m.youtube.com/shorts/1")!)?.toolkitSlug == "youtube")
        #expect(ContextualConnectorSuggestionMonitor.suggestion(for: URL(string: "https://example.com")!) == nil)
    }

    @Test("Relevant app pages map to their Composio toolkit")
    func commonAppMappings() {
        let expectations: [(String, String)] = [
            ("https://mail.google.com/mail/u/0/", "gmail"),
            ("https://calendar.google.com/calendar/u/0/r", "googlecalendar"),
            ("https://drive.google.com/drive/my-drive", "googledrive"),
            ("https://github.com/anthropics/skills", "github"),
            ("https://app.slack.com/client/workspace/channel", "slack"),
            ("https://www.notion.so/workspace", "notion"),
            ("https://www.figma.com/design/file", "figma"),
            ("https://trello.com/b/board", "trello"),
            ("https://app.asana.com/0/project/list", "asana")
        ]

        for (urlString, expectedToolkitSlug) in expectations {
            #expect(
                ContextualConnectorSuggestionMonitor.suggestion(for: URL(string: urlString)!)?.toolkitSlug
                    == expectedToolkitSlug
            )
        }
        #expect(ContextualConnectorSuggestionMonitor.suggestion(for: URL(string: "https://evilgithub.com")!) == nil)
    }

    @Test("GitHub examples match repository sections without exposing repository names")
    func githubSectionExamples() throws {
        func prompt(_ path: String, host: String = "github.com") throws -> ContextualConnectorSuggestion {
            let url = try #require(URL(string: "https://\(host)\(path)"))
            return try #require(ContextualConnectorSuggestionMonitor.suggestion(for: url))
        }
        let issues = try prompt("/private-owner/private-repo/issues/2?label=private-label")
        let pulls = try prompt("/private-owner/private-repo/pull/19/files")
        let actions = try prompt("/private-owner/private-repo/actions/runs/42/job/51")
        let releases = try prompt("/private-owner/private-repo/releases/tag/v2")
        let overview = try prompt("/private-owner/private-repo")
        #expect(issues.capabilities == ["Read issue details", "Read issue comments", "See issue labels"])
        #expect(pulls.capabilities == ["List changed files", "Read review comments", "See requested reviewers"])
        #expect(actions.capabilities == ["Check workflow runs", "See job results", "List run artifacts"])
        #expect(releases.capabilities == ["Find the latest release", "Read release notes", "List release assets"])
        #expect(try prompt("/issues") == issues)
        #expect(try prompt("/another-owner/another-repo/pulls", host: "www.github.com") == pulls)
        #expect(try prompt("/orgs/private-owner/actions") == overview)
        #expect(try prompt("/private-owner/private-repo/tree/main/actions") == overview)
        #expect(try prompt("/private-owner/private-repo/actions", host: "docs.github.com") == overview)
        #expect(Set([issues, pulls, actions, releases, overview].map(\.suppressionIdentifier)).count == 1)
    }

    @Test("Search Console suggests verified capabilities only on Console pages")
    func searchConsoleMapping() throws {
        let console = try #require(URL(string: "https://search.google.com/search-console?resource_id=example.com"))
        let proposal = try #require(ContextualConnectorSuggestionMonitor.suggestion(for: console))
        #expect(proposal.toolkit.slug == "google_search_console")
        #expect(proposal.toolkitName == "Google Search Console")
        #expect(proposal.capabilities == ["See top search queries", "Check URL indexing", "List sitemaps"])
        for otherPage in [
            "https://search.google.com/test/rich-results",
            "https://search.google.com/search-console-help",
            "https://search.google.com.example.com/search-console",
            "file://search.google.com/search-console"
        ] {
            let url = try #require(URL(string: otherPage))
            #expect(ContextualConnectorSuggestionMonitor.suggestion(for: url) == nil)
        }
    }

    @Test("Gmail and Drive use route types without exposing account or item identifiers")
    func googleWorkspaceExamples() throws {
        func prompt(_ address: String) throws -> ContextualConnectorSuggestion {
            try #require(ContextualConnectorSuggestionMonitor.suggestion(for: URL(string: address)!))
        }
        let mailbox = try prompt("https://mail.google.com/mail/u/7/#inbox")
        let thread = try prompt("https://mail.google.com/mail/u/7/#inbox/fixture-private-thread")
        let drafts = try prompt("https://mail.google.com/mail/#drafts")
        let search = try prompt("https://mail.google.com/mail/u/3/#search/fixture-private-search")
        let labels = try prompt("https://mail.google.com/mail/u/7/#label/fixture-private-label")
        #expect(mailbox.capabilities == ["Search mail", "Draft replies", "Organize messages"])
        #expect(thread.capabilities == ["Read the email thread", "Check message headers", "Find thread attachments"])
        #expect(drafts.capabilities.contains("Read a draft"))
        #expect(search.capabilities.contains("Find matching emails"))
        #expect(labels.capabilities.contains("Find emails by label"))
        #expect(try prompt("https://mail.google.com/mail/u/2/#sent/another-thread") == thread)
        #expect(try prompt("https://mail.google.com/chat/u/7/#inbox/fixture-private-thread") == mailbox)
        #expect(Set([mailbox, thread, drafts, search, labels].map(\.suppressionIdentifier)).count == 1)

        let home = try prompt("https://drive.google.com/drive/u/7/my-drive")
        let folder = try prompt("https://drive.google.com/drive/u/7/folders/fixture-private-folder")
        let file = try prompt("https://drive.google.com/file/d/fixture-private-file/view?usp=sharing")
        let shared = try prompt("https://drive.google.com/drive/shared-with-me")
        let recent = try prompt("https://drive.google.com/drive/u/3/recent")
        #expect(home.capabilities == ["Find files", "Read documents", "Organize Drive"])
        #expect(folder.capabilities.contains("List files in a folder"))
        #expect(file.capabilities.contains("See who has access"))
        #expect(shared.capabilities.contains("Find shared files"))
        #expect(recent.capabilities.contains("Find recently edited files"))
        #expect(try prompt("https://drive.google.com/drive/folders/another-folder") == folder)
        #expect(try prompt("https://drive.google.com/drive/u/7/folders") == home)
        #expect(Set([home, folder, file, shared, recent].map(\.suppressionIdentifier)).count == 1)

        let proposals = [mailbox, thread, drafts, search, labels, home, folder, file, shared, recent]
        #expect(proposals.allSatisfy { proposal in
            !proposal.capabilities.contains { $0.contains("fixture-private") }
                && !proposal.suppressionIdentifier.contains("fixture-private")
        })
    }

    @Test("Search Console examples follow the report and share the service preference")
    func searchConsoleReportExamples() throws {
        let root = "https://search.google.com/search-console"
        func prompt(_ route: String) throws -> ContextualConnectorSuggestion {
            let url = try #require(URL(string: root + route))
            return try #require(ContextualConnectorSuggestionMonitor.suggestion(for: url))
        }
        let performance = try prompt("/performance/search-analytics?resource_id=private.example")
        let indexing = try prompt("/index/drilldown?resource_id=private.example")
        let inspection = try prompt("/inspect?id=another-private-value")
        let sitemaps = try prompt("/sitemaps/")
        #expect(performance.capabilities == ["See top search queries", "Compare clicks and impressions", "Find top pages"])
        #expect(indexing.capabilities == ["Inspect a URL", "See indexing status", "Check Google’s last crawl"])
        #expect(inspection == indexing)
        #expect(sitemaps.capabilities == ["List submitted sitemaps", "Check sitemap status", "Submit a sitemap"])
        #expect(try prompt("/performance-extra").capabilities == prompt("/").capabilities)
        #expect(try prompt("/sitemaps?resource_id=other.example") == sitemaps)
        #expect(Set([performance, indexing, inspection, sitemaps].map(\.suppressionIdentifier)).count == 1)
    }

    @MainActor
    @Test("A stale report prompt cannot start sign-in or change the service’s preference")
    func searchConsoleReportChangeRevalidatesDecisions() throws {
        let suite = "ContextualConsoleReport-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let base = "https://search.google.com/search-console"
        let provider = StubBrowserPageURLProvider(url: URL(string: base + "/index"))
        let monitor = ContextualConnectorSuggestionMonitor(browserPageURLProvider: provider, userDefaults: defaults)
        monitor.refresh()
        let old = try #require(monitor.suggestion)
        provider.url = URL(string: base + "/sitemaps")
        monitor.declinePermanently(old)
        #expect(!monitor.beginConnection(for: old))
        let current = try #require(monitor.suggestion)
        #expect(current.capabilities.contains("Submit a sitemap"))
        monitor.snooze(current)
        provider.url = URL(string: base + "/performance/search-analytics")
        monitor.refresh()
        #expect(monitor.suggestion == nil)
    }

    @MainActor
    @Test("Browser navigation refreshes the active prompt and queued work respects stop")
    func browserNavigationRefreshesActivePrompt() async throws {
        let suite = "ContextualBrowserNavigation-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let provider = StubBrowserPageURLProvider(url: URL(string: "https://github.com/owner/repo/issues"))
        let monitor = ContextualConnectorSuggestionMonitor(browserPageURLProvider: provider, userDefaults: defaults)
        monitor.start()
        defer { monitor.stop() }
        #expect(monitor.suggestion?.capabilities.contains("Read issue comments") == true)
        provider.url = URL(string: "https://github.com/owner/repo/actions")
        NotificationCenter.default.post(name: BrowserBridge.pageChanged, object: nil)
        let deadline = ContinuousClock.now + .seconds(1)
        while monitor.suggestion?.capabilities.contains("See job results") != true,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(monitor.suggestion?.capabilities.contains("See job results") == true)
        provider.url = URL(string: "https://github.com/owner/repo/issues")
        NotificationCenter.default.post(name: BrowserBridge.pageChanged, object: nil)
        monitor.stop()
        try await Task.sleep(for: .milliseconds(25))
        #expect(monitor.suggestion == nil)
    }

    @MainActor
    @Test("No suppresses while Not now expires")
    func choicesPersist() {
        let suiteName = "ContextualConnectorSuggestionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var currentDate = Date(timeIntervalSince1970: 1_000)
        let provider = StubBrowserPageURLProvider(url: URL(string: "https://youtube.com/watch?v=1"))
        let monitor = ContextualConnectorSuggestionMonitor(
            browserPageURLProvider: provider,
            userDefaults: defaults,
            now: { currentDate }
        )

        monitor.refresh()
        let initialSuggestion = monitor.suggestion!
        monitor.snooze(initialSuggestion)
        monitor.refresh()
        #expect(monitor.suggestion == nil)

        currentDate.addTimeInterval(ContextualConnectorSuggestionMonitor.defaultSnoozeDuration + 1)
        monitor.refresh()
        #expect(monitor.suggestion != nil)

        monitor.declinePermanently(monitor.suggestion!)
        monitor.refresh()
        #expect(monitor.suggestion == nil)
    }

    @MainActor
    @Test("A page switch invalidates decisions before the next refresh")
    func decisionsRequireTheCurrentBrowserPage() throws {
        let suiteName = "ContextualConnectorSuggestionTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let console = try #require(URL(string: "https://search.google.com/search-console"))
        let otherPage = try #require(URL(string: "https://search.google.com/help"))
        let provider = StubBrowserPageURLProvider(url: console)
        let monitor = ContextualConnectorSuggestionMonitor(browserPageURLProvider: provider, userDefaults: defaults)

        monitor.refresh()
        let proposal = try #require(monitor.suggestion)
        provider.url = otherPage
        #expect(!monitor.beginConnection(for: proposal))
        #expect(monitor.suggestion == nil)

        provider.url = console
        monitor.refresh()
        provider.url = otherPage
        monitor.declinePermanently(proposal)
        provider.url = console
        monitor.refresh()
        #expect(monitor.suggestion == proposal)

        provider.url = otherPage
        monitor.snooze(proposal)
        provider.url = console
        monitor.refresh()
        #expect(monitor.suggestion == proposal)
    }

    @MainActor
    @Test("Decisions require a readable browser page and leave the prompt eligible when it returns")
    func decisionsRequireReadablePage() throws {
        let suite = "ContextualUnreadablePage-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = try #require(URL(string: "https://search.google.com/search-console"))
        let provider = StubBrowserPageURLProvider(url: url)
        let monitor = ContextualConnectorSuggestionMonitor(browserPageURLProvider: provider, userDefaults: defaults)
        let decisions: [(ContextualConnectorSuggestion) -> Void] = [
            { #expect(!monitor.beginConnection(for: $0)) },
            { monitor.declinePermanently($0) },
            { monitor.snooze($0) },
        ]
        for decision in decisions {
            provider.url = url
            monitor.refresh()
            let proposal = try #require(monitor.suggestion)
            provider.url = nil
            decision(proposal)
            #expect(monitor.suggestion == nil)
        }
        #expect(defaults.object(forKey: ContextualConnectorSuggestionMonitor.suppressedIdentifiersPreferenceKey) == nil)
        #expect(defaults.object(forKey: ContextualConnectorSuggestionMonitor.snoozeDatesPreferenceKey) == nil)
        provider.url = url
        monitor.refresh()
        #expect(monitor.suggestion != nil)
    }

    @MainActor
    @Test("Sign-in keeps its originating suggestion through redirects and allows retry")
    func connectionLifecycle() async throws {
        let suiteName = "ContextualConnectorSuggestionTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let originalURL = try #require(URL(string: "https://mail.google.com/mail/"))
        let provider = StubBrowserPageURLProvider(url: originalURL)
        let monitor = ContextualConnectorSuggestionMonitor(browserPageURLProvider: provider, userDefaults: defaults)

        monitor.refresh()
        let proposal = try #require(monitor.suggestion)
        #expect(monitor.beginConnection(for: proposal))
        #expect(!monitor.beginConnection(for: proposal))
        provider.url = URL(string: "https://accounts.google.com/")
        monitor.refresh()
        #expect(monitor.suggestion == proposal)

        monitor.finishConnection(for: proposal, connected: false)
        monitor.refresh()
        #expect(monitor.suggestion == proposal)
        #expect(monitor.beginConnection(for: proposal))
        monitor.finishConnection(for: proposal, connected: true)
        #expect(monitor.connectionConfirmation == proposal)
        // A user may still be in the browser or reading the confirmation
        // with assistive technology when the old three-second timeout passed.
        try await Task.sleep(for: .milliseconds(3200))
        monitor.refresh()
        #expect(monitor.suggestion == proposal)
        #expect(monitor.connectionConfirmation == proposal)
        #expect(!monitor.beginConnection(for: proposal))
        monitor.dismissConnectionConfirmation()
        #expect(monitor.suggestion == nil)
        #expect(monitor.connectionConfirmation == nil)

        provider.url = originalURL
        monitor.refresh()
        #expect(monitor.suggestion == proposal, "Successful sign-in must not permanently suppress the site")
        provider.url = URL(string: "https://github.com/")
        monitor.refresh()
        #expect(!monitor.beginConnection(for: proposal))
        #expect(monitor.suggestion?.toolkitSlug == "github")
    }
}

private final class StubBrowserPageURLProvider: BrowserPageURLProviding {
    var url: URL?
    init(url: URL?) { self.url = url }
    func currentFrontmostBrowserURL() -> URL? { url }
}

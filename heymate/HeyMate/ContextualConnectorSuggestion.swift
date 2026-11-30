//
//  ContextualConnectorSuggestion.swift
//  HeyMate
//
//  URL-only browser context for optional Composio suggestions. Reads the
//  frontmost browser's AX document URL; never reads screenshots, page text,
//  history, or background tabs.
//

import AppKit
import ApplicationServices
import Combine
import Foundation

struct ContextualConnectorSuggestion: Equatable, Sendable {
    let hostname: String
    let toolkitSlug: String
    let toolkitName: String
    let capabilities: [String]

    var suppressionIdentifier: String { "\(hostname)|\(toolkitSlug)" }

    var toolkit: ComposioToolkit {
        ComposioToolkit(
            slug: toolkitSlug,
            name: toolkitName,
            description: "Connect \(toolkitName) through Composio.",
            logoURL: nil,
            toolCount: 0,
            categories: [],
            usesComposioManagedAuth: true,
            requiresNoAuthentication: false
        )
    }
}

protocol BrowserPageURLProviding {
    func currentFrontmostBrowserURL() -> URL?
}

struct AccessibilityBrowserPageURLProvider: BrowserPageURLProviding {
    private static let webAreaRole = "AXWebArea"
    nonisolated private static let browserBundleIdentifiers: Set<String> = [
        "com.apple.Safari",
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "company.thebrowser.Browser"
    ]

    nonisolated static func supportsBrowser(bundleID: String?) -> Bool {
        bundleID.map(browserBundleIdentifiers.contains) ?? false
    }

    func currentFrontmostBrowserURL() -> URL? {
        guard let application = NSWorkspace.shared.frontmostApplication,
              Self.supportsBrowser(bundleID: application.bundleIdentifier) else { return nil }

        let accessibilityApplication = AXUIElementCreateApplication(application.processIdentifier)
        guard let focusedWindow = accessibilityElementAttribute(
            accessibilityApplication,
            attribute: kAXFocusedWindowAttribute as CFString
        ) else { return nil }

        if let documentURL = urlAttribute(focusedWindow, attribute: kAXDocumentAttribute as CFString) {
            return documentURL
        }

        // Prefer the focused page when the window contains multiple web areas.
        var focused = accessibilityElementAttribute(accessibilityApplication, attribute: kAXFocusedUIElementAttribute as CFString)
        for _ in 0..<16 {
            guard let element = focused else { break }
            if stringAttribute(element, attribute: kAXRoleAttribute as CFString) == Self.webAreaRole,
               let url = webAreaURL(element) {
                return url
            }
            if CFEqual(element, focusedWindow) { break }
            focused = accessibilityElementAttribute(element, attribute: kAXParentAttribute as CFString)
        }

        // Chromium exposes URL on its web-area child instead of window.
        // Search roles only, stop at web area, and never request title/value
        // or descend into page content.
        var pendingElements: [AXUIElement] = [focusedWindow]
        var visitedElementCount = 0
        while !pendingElements.isEmpty, visitedElementCount < 80 {
            let element = pendingElements.removeFirst()
            visitedElementCount += 1
            let role = stringAttribute(element, attribute: kAXRoleAttribute as CFString)
            if role == Self.webAreaRole {
                if let url = webAreaURL(element) { return url }
                continue
            }
            guard let children = accessibilityElementArrayAttribute(
                    element,
                    attribute: kAXChildrenAttribute as CFString
                  ) else { continue }
            pendingElements.append(contentsOf: children)
        }
        return nil
    }

    private func webAreaURL(_ element: AXUIElement) -> URL? {
        urlAttribute(element, attribute: kAXURLAttribute as CFString)
            ?? urlAttribute(element, attribute: kAXDocumentAttribute as CFString)
    }

    private func accessibilityElementAttribute(
        _ element: AXUIElement,
        attribute: CFString
    ) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func accessibilityElementArrayAttribute(
        _ element: AXUIElement,
        attribute: CFString
    ) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? [AXUIElement]
    }

    private func stringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    private func urlAttribute(_ element: AXUIElement, attribute: CFString) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        if let url = value as? URL { return url }
        guard let string = value as? String else { return nil }
        return URL(string: string)
    }
}

@MainActor
final class ContextualConnectorSuggestionMonitor: ObservableObject {
    nonisolated static let suppressedIdentifiersPreferenceKey = "contextualConnectorSuppressedIdentifiers"
    nonisolated static let snoozeDatesPreferenceKey = "contextualConnectorSnoozeDates"
    nonisolated static let defaultSnoozeDuration: TimeInterval = 60 * 60 * 24

    @Published private(set) var suggestion: ContextualConnectorSuggestion?
    @Published private(set) var connectionConfirmation: ContextualConnectorSuggestion?

    private let browserPageURLProvider: BrowserPageURLProviding
    private let userDefaults: UserDefaults
    private let now: () -> Date
    private var refreshTimer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var browserNavigationObserver: NSObjectProtocol?
    private var connectingSuggestion: ContextualConnectorSuggestion?
    private var connectionAttempt: UUID?
    private var failedConnectionHost: String?

    init(
        browserPageURLProvider: BrowserPageURLProviding? = nil,
        userDefaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.browserPageURLProvider = browserPageURLProvider ?? AccessibilityBrowserPageURLProvider()
        self.userDefaults = userDefaults
        self.now = now
    }

    func start() {
        guard refreshTimer == nil else { return }
        scheduleRefreshTimer()
        refresh()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, refreshTimer != nil else { return }
                scheduleRefreshTimer()
                refresh()
            }
        }
        browserNavigationObserver = NotificationCenter.default.addObserver(
            forName: BrowserBridge.pageChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, refreshTimer != nil else { return }
                refresh()
            }
        }
    }

    private func scheduleRefreshTimer() {
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let interval: TimeInterval = AccessibilityBrowserPageURLProvider.supportsBrowser(bundleID: frontmost) ? 1.5 : 8
        guard refreshTimer?.timeInterval != interval else { return }
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] timer in
            let timerID = ObjectIdentifier(timer)
            Task { @MainActor [weak self] in
                guard let self, let refreshTimer, ObjectIdentifier(refreshTimer) == timerID else { return }
                scheduleRefreshTimer()
                refresh()
            }
        }
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
        if let browserNavigationObserver {
            NotificationCenter.default.removeObserver(browserNavigationObserver)
        }
        browserNavigationObserver = nil
        connectingSuggestion = nil
        connectionAttempt = nil
        failedConnectionHost = nil
        connectionConfirmation = nil
        suggestion = nil
    }

    func refresh() {
        // OAuth opens another browser page. Keep the originating prompt visible
        // until the connection resolves, even if that page has no matching rule.
        guard connectingSuggestion == nil, connectionConfirmation == nil else { return }
        updateSuggestion(for: browserPageURLProvider.currentFrontmostBrowserURL())
    }

    private func updateSuggestion(for url: URL?) {
        if let failedConnectionHost, url?.host?.lowercased() == failedConnectionHost { return }
        failedConnectionHost = nil
        guard let candidate = url.flatMap(Self.suggestion(for:)),
              !isSuppressed(candidate),
              !isSnoozed(candidate) else {
            if suggestion != nil { suggestion = nil }
            return
        }
        if suggestion != candidate { suggestion = candidate }
    }

    func beginConnection(for proposal: ContextualConnectorSuggestion) -> Bool {
        guard acceptsDecision(for: proposal) else { return false }
        failedConnectionHost = nil
        connectingSuggestion = proposal
        connectionAttempt = UUID()
        return true
    }

    func acceptsDecision(for proposal: ContextualConnectorSuggestion) -> Bool {
        guard connectingSuggestion == nil, connectionConfirmation == nil, suggestion == proposal else { return false }
        // The passive card can still be visible between browser refreshes.
        let page = browserPageURLProvider.currentFrontmostBrowserURL()
        if let failedConnectionHost, page?.host?.lowercased() == failedConnectionHost { return true }
        guard page.flatMap(Self.suggestion(for:)) == proposal else {
            updateSuggestion(for: page)
            return false
        }
        return true
    }

    func connect(_ proposal: ContextualConnectorSuggestion, using connections: ComposioConnectionsRuntime) async {
        let state = connections.state(for: proposal.toolkitSlug)
        guard state != .connecting, !state.isConnected, beginConnection(for: proposal),
              let attempt = connectionAttempt else { return }
        await connections.connect(proposal.toolkit, onConnected: {
            guard self.connectionAttempt == attempt else { return }
            self.finishConnection(for: proposal, connected: true)
        })
        guard connectionAttempt == attempt else { return }
        finishConnection(for: proposal, connected: connections.state(for: proposal.toolkitSlug).isConnected)
    }

    func stopWaiting(for proposal: ContextualConnectorSuggestion, using connections: ComposioConnectionsRuntime) {
        if connections.stopWaitingForSignIn(proposal.toolkitSlug) {
            finishConnection(for: proposal, connected: false)
        }
    }

    func finishConnection(for proposal: ContextualConnectorSuggestion, connected: Bool) {
        guard connectingSuggestion == proposal else { return }
        connectingSuggestion = nil
        connectionAttempt = nil
        guard suggestion == proposal else { return }
        if connected {
            connectionConfirmation = proposal
        } else {
            // Leave Retry reachable while the user remains on the consent page.
            failedConnectionHost = browserPageURLProvider.currentFrontmostBrowserURL()?.host?.lowercased()
        }
    }

    func dismissConnectionConfirmation() {
        guard connectionConfirmation != nil else { return }
        connectionConfirmation = nil
        suggestion = nil
    }

    func declinePermanently(_ suggestion: ContextualConnectorSuggestion) {
        guard acceptsDecision(for: suggestion) else { return }
        var suppressedIdentifiers = Set(
            userDefaults.stringArray(forKey: Self.suppressedIdentifiersPreferenceKey) ?? []
        )
        suppressedIdentifiers.insert(suggestion.suppressionIdentifier)
        userDefaults.set(suppressedIdentifiers.sorted(), forKey: Self.suppressedIdentifiersPreferenceKey)
        if self.suggestion == suggestion {
            failedConnectionHost = nil
            self.suggestion = nil
        }
    }

    func snooze(_ suggestion: ContextualConnectorSuggestion) {
        guard acceptsDecision(for: suggestion) else { return }
        var snoozeDates = userDefaults.dictionary(forKey: Self.snoozeDatesPreferenceKey) as? [String: Date] ?? [:]
        snoozeDates[suggestion.suppressionIdentifier] = now().addingTimeInterval(Self.defaultSnoozeDuration)
        userDefaults.set(snoozeDates, forKey: Self.snoozeDatesPreferenceKey)
        if self.suggestion == suggestion {
            failedConnectionHost = nil
            self.suggestion = nil
        }
    }

    nonisolated static func suggestion(for url: URL) -> ContextualConnectorSuggestion? {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let hostname = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) else {
            return nil
        }

        if hostname == "search.google.com",
           url.path == "/search-console" || url.path.hasPrefix("/search-console/") {
            // Only the report name informs the examples. Property IDs and
            // inspected URLs can be present in the query and stay out of them.
            let report = url.path.split(separator: "/").dropFirst().first
            let capabilities: [String]
            switch report {
            case "performance", "search-analytics":
                capabilities = ["See top search queries", "Compare clicks and impressions", "Find top pages"]
            case "index", "inspect":
                capabilities = ["Inspect a URL", "See indexing status", "Check Google’s last crawl"]
            case "sitemaps":
                capabilities = ["List submitted sitemaps", "Check sitemap status", "Submit a sitemap"]
            default:
                capabilities = ["See top search queries", "Check URL indexing", "List sitemaps"]
            }
            return ContextualConnectorSuggestion(
                hostname: hostname,
                toolkitSlug: "google_search_console",
                toolkitName: "Google Search Console",
                capabilities: capabilities
            )
        }

        let rules: [(hosts: [String], slug: String, name: String, capabilities: [String])] = [
            (["youtube.com", "youtu.be"], "youtube", "YouTube", ["Search videos", "Read channel stats", "Manage subscriptions"]),
            (["mail.google.com"], "gmail", "Gmail", ["Search mail", "Draft replies", "Organize messages"]),
            (["calendar.google.com"], "googlecalendar", "Google Calendar", ["Read events", "Find free time", "Create events"]),
            (["drive.google.com"], "googledrive", "Google Drive", ["Find files", "Read documents", "Organize Drive"]),
            (["github.com"], "github", "GitHub", ["Read issues", "Review pull requests", "Inspect repositories"]),
            (["slack.com"], "slack", "Slack", ["Search messages", "Read channels", "Draft replies"]),
            (["notion.so", "notion.site"], "notion", "Notion", ["Search pages", "Read databases", "Create pages"]),
            (["figma.com"], "figma", "Figma", ["Read files", "Inspect components", "Find designs"]),
            (["trello.com"], "trello", "Trello", ["Read boards", "Create cards", "Update lists"]),
            (["asana.com"], "asana", "Asana", ["Read projects", "Create tasks", "Update work"])
        ]

        guard let rule = rules.first(where: { rule in
            rule.hosts.contains { candidateHost in
                hostname == candidateHost || hostname.hasSuffix(".\(candidateHost)")
            }
        }) else {
            return nil
        }

        let contextualExamples = switch hostname {
        case "mail.google.com": gmailExamples(url)
        case "drive.google.com": googleDriveExamples(path: url.path)
        default: githubExamples(hostname: hostname, path: url.path)
        }
        return ContextualConnectorSuggestion(
            hostname: rule.hosts[0],
            toolkitSlug: rule.slug,
            toolkitName: rule.name,
            capabilities: contextualExamples ?? rule.capabilities
        )
    }

    private nonisolated static func gmailExamples(_ url: URL) -> [String]? {
        let path = url.path.split(separator: "/")
        guard path == ["mail"] || (path.count == 3 && path[0] == "mail" && path[1] == "u"
            && path[2].allSatisfy(\.isASCII) && path[2].allSatisfy(\.isNumber)) else { return nil }
        // Use Gmail's route name only. IDs, search terms, and label names
        // never become part of the suggestion or its stored preference.
        let route = url.fragment?.split(separator: "/") ?? []
        switch route.first {
        case "drafts":
            return ["List saved drafts", "Read a draft", "Update a draft"]
        case "search":
            return ["Find matching emails", "Read matching threads", "See message labels"]
        case "label":
            return ["Find emails by label", "List mailbox labels", "Read a labeled thread"]
        case "inbox", "sent", "all", "starred", "important":
            guard route.count > 1 else { return nil }
            return ["Read the email thread", "Check message headers", "Find thread attachments"]
        default:
            return nil
        }
    }

    private nonisolated static func googleDriveExamples(path: String) -> [String]? {
        let components = path.split(separator: "/")
        if components.count >= 4, components[0] == "file",
           components[1] == "d", components[3] == "view" {
            return ["Check file details", "See who has access", "Read file comments"]
        }
        guard components.first == "drive" else { return nil }
        var route = components.dropFirst()
        if route.first == "u", route.count >= 3,
           route[route.index(after: route.startIndex)].allSatisfy({ $0.isASCII && $0.isNumber }) {
            route = route.dropFirst(2)
        }
        switch route.first {
        case "shared-with-me", "shared-drives":
            return ["Find shared files", "Check file access", "List shared drives"]
        case "folders" where route.count > 1:
            return ["List files in a folder", "Find a subfolder", "Check folder access"]
        case "recent":
            return ["Find recently edited files", "Check modification dates", "Find files by type"]
        default:
            return nil
        }
    }

    private nonisolated static func githubExamples(hostname: String, path: String) -> [String]? {
        guard hostname == "github.com" || hostname == "www.github.com" else { return nil }
        let components = path.split(separator: "/")
        let section: Substring?
        if components.count == 1 {
            section = components.first
        } else {
            // These prefixes lead to account, organization, or discovery
            // pages, so they cannot identify a repository owner here.
            let otherSections: Set<Substring> = ["orgs", "users", "settings", "topics", "search",
                "collections", "marketplace", "features", "apps", "sponsors", "enterprises"]
            guard let owner = components.first, !otherSections.contains(owner) else { return nil }
            section = components.dropFirst(2).first
        }
        switch section {
        case "issues":
            return ["Read issue details", "Read issue comments", "See issue labels"]
        case "pull", "pulls":
            return ["List changed files", "Read review comments", "See requested reviewers"]
        case "actions" where components.count >= 3:
            return ["Check workflow runs", "See job results", "List run artifacts"]
        case "releases" where components.count >= 3:
            return ["Find the latest release", "Read release notes", "List release assets"]
        default:
            return nil
        }
    }

    private func isSuppressed(_ suggestion: ContextualConnectorSuggestion) -> Bool {
        let identifiers = userDefaults.stringArray(forKey: Self.suppressedIdentifiersPreferenceKey) ?? []
        return identifiers.contains(suggestion.suppressionIdentifier)
    }

    private func isSnoozed(_ suggestion: ContextualConnectorSuggestion) -> Bool {
        let snoozeDates = userDefaults.dictionary(forKey: Self.snoozeDatesPreferenceKey) as? [String: Date] ?? [:]
        guard let snoozeDate = snoozeDates[suggestion.suppressionIdentifier] else { return false }
        return snoozeDate > now()
    }
}

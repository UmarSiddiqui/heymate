//
//  SupportLinks.swift
//  HeyMate
//
//  The outbound URLs the support section opens. Kept as one table so a moved
//  community link is a single edit rather than a grep across view files.
//

import AppKit
import Foundation

nonisolated enum SupportLinks {

    struct Destination: Identifiable {
        let id: String
        let title: String
        var subtitle: String? = nil
        let symbolName: String
        let url: URL
    }

    static let repositoryURLString = "https://github.com/UmarSiddiqui/heymate"
    static let permissionsPageURLString = "https://sayheymate.com/permissions"
    static let changelogURLString = "https://sayheymate.com/changelog"
    static let feedbackEmailAddress = "hello@sayheymate.com"
    static let communityChatURLString = "https://chat.whatsapp.com/Klm4fLvHFE8DFq2HKkOY0k"
    static let sponsorURLString = "https://github.com/sponsors/UmarSiddiqui"

    /// Issue URLs name the forms in `.github/ISSUE_TEMPLATE/`; rename them together.
    static let destinations: [Destination] = [
        Destination(
            id: "report-a-bug",
            title: "Report a bug",
            symbolName: "ladybug",
            url: URL(string: "\(repositoryURLString)/issues/new?template=bug.yml")!
        ),
        Destination(
            id: "request-a-feature",
            title: "Request a feature",
            symbolName: "lightbulb",
            url: URL(string: "\(repositoryURLString)/issues/new?template=feature.yml")!
        ),
        Destination(
            id: "community-chat",
            title: "Join the WhatsApp group",
            subtitle: "Ask questions and share what you built.",
            symbolName: "bubble.left.and.bubble.right",
            url: URL(string: communityChatURLString)!
        ),
        Destination(
            id: "email-feedback",
            title: "Email feedback",
            subtitle: "Your version and Mac are filled in.",
            symbolName: "envelope",
            url: feedbackEmailURL
        ),
        Destination(
            id: "support",
            title: "Support HeyMate",
            subtitle: "Chip in on GitHub Sponsors.",
            symbolName: "heart",
            url: URL(string: sponsorURLString)!
        ),
        Destination(
            id: "permissions",
            title: "Why each permission",
            symbolName: "hand.raised",
            url: URL(string: permissionsPageURLString)!
        ),
        Destination(
            id: "issues",
            title: "Browse issues",
            symbolName: "list.bullet.rectangle",
            url: URL(string: "\(repositoryURLString)/issues")!
        ),
        Destination(
            id: "source",
            title: "Source code",
            symbolName: "chevron.left.forwardslash.chevron.right",
            url: URL(string: repositoryURLString)!
        ),
        Destination(
            id: "licenses",
            title: "Licenses",
            symbolName: "doc.text",
            url: URL(string: "\(repositoryURLString)/blob/main/heymate/THIRD_PARTY_NOTICES.md")!
        )
    ]

    /// A mailto draft carrying the details every report needs, so the first
    /// reply doesn't have to ask which build and which Mac.
    static var feedbackEmailURL: URL {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = feedbackEmailAddress
        components.queryItems = [
            URLQueryItem(name: "subject", value: "HeyMate feedback"),
            URLQueryItem(name: "body", value: "\n\n---\n\(diagnosticsSummary)")
        ]
        return components.url ?? URL(string: "mailto:\(feedbackEmailAddress)")!
    }

    static var diagnosticsSummary: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        #if arch(arm64)
        let architecture = "Apple silicon"
        #else
        let architecture = "Intel"
        #endif
        return """
        HeyMate \(version) (\(build))
        \(ProcessInfo.processInfo.operatingSystemVersionString), \(architecture)
        """
    }

    @MainActor
    static func open(_ destination: Destination) {
        NSWorkspace.shared.open(destination.url)
    }
}

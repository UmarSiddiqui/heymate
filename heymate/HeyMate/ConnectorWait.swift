//
//  ConnectorWait.swift
//  HeyMate
//
//  The first Talk turn after launch used to wait for every connector to come
//  back before asking the model. A Composio tools/list that hangs makes that
//  wait a minute (60 s handshake timeout, then a retry). A question that
//  names no app does not need those tools, so it waits only briefly.
//

import Foundation

nonisolated enum ConnectorWait {
    /// What a question asking an app for something usually says.
    static let appWords = [
        "gmail", "email", "e-mail", "mail", "inbox", "calendar", "meeting", "schedule", "event", "remind",
        "drive", "doc", "sheet", "slide", "slack", "notion", "github", "linear", "jira", "figma", "spotify",
        "send", "message", "post", "tweet", "reply", "draft", "account", "connector", "integration", "app",
    ]

    /// How long to wait for connectors still coming back, or nil to wait for
    /// them all: a question naming an app (or one of `connectedNames`) needs its tools.
    static func limit(for transcript: String, connectedNames: [String] = []) -> TimeInterval? {
        let lowered = transcript.lowercased()
        let names = appWords + connectedNames.map { $0.lowercased() }.filter { $0.count >= 3 }
        return names.contains { lowered.contains($0) } ? nil : 2
    }
}

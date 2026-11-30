//
//  ApprovalMode.swift
//  HeyMate
//
//  One switch for how often HeyMate stops to ask. "Ask me" is the default
//  and keeps every existing gate. "Full access" lets ordinary work through
//  without a card: computer clicks and typing, reversible connector writes,
//  and job plans.
//
//  The floor never moves. Credentials are refused outright, and sending,
//  deleting, paying, and destructive keys always ask, in either mode.
//

import Foundation

nonisolated enum ApprovalMode: String, CaseIterable, Sendable {
    case askMe
    case fullAccess

    static let preferenceKey = "approvalMode"

    var title: String {
        switch self {
        case .askMe: return "Ask me"
        case .fullAccess: return "Full access"
        }
    }

    static func current(_ defaults: UserDefaults = .standard) -> ApprovalMode {
        defaults.string(forKey: preferenceKey).flatMap(ApprovalMode.init(rawValue:)) ?? .askMe
    }

    /// The connector policy in force. Full access lifts reversible writes
    /// only; `ConnectorApprovalPolicy` still asks for sends and deletes.
    func connectorPolicy(_ chosen: ConnectorApprovalPolicy) -> ConnectorApprovalPolicy {
        self == .fullAccess ? .askForExternalEffects : chosen
    }

    /// Computer input that may run without a card. Destructive chords
    /// (quit, close, delete) always ask; protected labels such as Send and
    /// Delete are refused by the executor before any click.
    func skipsComputerUseApproval(for risk: ConnectorToolRisk) -> Bool {
        self == .fullAccess && risk < .destructive
    }

    /// A plan may start on its own only in full access and only when it
    /// does not touch the floor.
    func autoApprovesPlan(_ planText: String) -> Bool {
        self == .fullAccess && ApprovalFloor.reasonPlanNeedsHuman(planText) == nil
    }
}

/// Words that mean a plan crosses the line no mode lifts. Deliberately
/// broad: a false alarm costs one click, a miss could send an email.
/// Matched as whole words, so "display" is not "pay".
nonisolated enum ApprovalFloor {
    private static let operationTriggers: [(reason: String, words: [String])] = [
        ("sends something", ["send", "sends", "sending", "email", "emails", "e-mail", "e-mails", "reply", "forward", "forwards", "forwarding", "post", "publish", "tweet", "invite", "share"]),
        ("deletes something", ["delete", "deletes", "deleting", "remove", "removes", "removing", "rm", "trash", "trashes", "trashing", "erase", "wipe", "drop", "overwrite", "force-push", "--force", "--hard"]),
        ("handles money or credentials", ["pay", "payment", "purchase", "buy", "checkout", "transfer", "password", "passwords", "credential", "credentials", "token", "tokens", "secret", "secrets"]),
    ]

    /// Why this plan still needs a yes, or nil when full access may start it.
    static func reasonPlanNeedsHuman(_ planText: String) -> String? {
        // Keep the floor for actions in the same plan. Mask only words that
        // describe removing a label or clearly refer to existing mail.
        let labelNameWord = #"(?!(?:and|or|then|emails?|messages?|threads?|files?|from|off)\b)[\w"'“”’-]+"#
        let labelRemoval = #"(?i)\bremov(?:e|es|ing)\b(?=[ \t]+(?:"# + labelNameWord
            + #"[ \t]+){0,6}(?:e-?mail[ \t]+)?labels?(?:[ \t]+"# + labelNameWord + #"){0,4}[ \t]+(?:from|off)\b)"#
        let removingLabels = planText.replacingOccurrences(
            of: labelRemoval, with: "detach", options: .regularExpression)
        let mailNoun = #"(?i)(\b(?:label(?:s|ing)?|unlabel|tag(?:s|ging)?|find|fetch|read|review|search for|categorize|remove|delete|trash|existing|matching|selected|these|those|this|that|my|your|their|the|an?|all|from|off|in|labels? to)[ \t]+)e-?mails?\b"#
        let mailPlural = #"(?i)(\b(?:label(?:s|ing)?|tag(?:s|ging)?|categorize|from|off|labels? to)(?:[ \t]+"#
            + labelNameWord + #"){0,4}[ \t]+)e-?mails\b"#
        let mailReferences = removingLabels
            .replacingOccurrences(of: mailNoun, with: "$1mail", options: .regularExpression)
            .replacingOccurrences(of: mailPlural, with: "$1mail", options: .regularExpression)
        return reasonOperationNeedsHuman(mailReferences)
    }

    /// Command and UI approval checks use the original, conservative vocabulary.
    static func reasonOperationNeedsHuman(_ text: String) -> String? {
        let words = Set(text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted)
            .filter { !$0.isEmpty })
        for trigger in operationTriggers where trigger.words.contains(where: words.contains) {
            return trigger.reason
        }
        return nil
    }
}

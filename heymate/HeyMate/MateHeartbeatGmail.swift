import Foundation

/// Reads a bounded set of unread inbox subjects through the selected connection.
/// Gmail's own categories sort out what is worth an idea: promotions, social and
/// forum mail never count, and an automated notice counts only when it names a
/// date or needs something done.
nonisolated enum MateHeartbeatGmail {
    static let toolkitSlug = "gmail"
    private static let endpoint = "https://gmail.googleapis.com/gmail/v1/users/me/messages"

    static func subjectLines(
        for account: MateHeartbeatGoogleProxy.Account,
        transport: @escaping MateHeartbeatGoogleProxy.Transport = { try await MateHeartbeatGoogleProxy.send($0) }
    ) async -> [String]? {
        guard let messages = await MateHeartbeatGoogleProxy.read(MessageList.self, for: account, endpoint: endpoint, query: [
            "q": "in:inbox is:unread newer_than:14d -category:promotions -category:social -category:forums",
            "maxResults": String(fetchLimit),
            "fields": "messages(id,threadId)",
        ], transport: transport) else { return nil }

        var seenThreads = Set<String>()
        let recent = (messages.messages ?? []).prefix(fetchLimit).filter { message in
            isMessageID(message.id) && seenThreads.insert(message.threadId ?? message.id).inserted
        }
        guard !Task.isCancelled else { return nil }
        guard !recent.isEmpty else { return [] }

        return await withTaskGroup(of: (Int, Message?).self) { group in
            for (index, message) in recent.enumerated() {
                group.addTask {
                    let result = await MateHeartbeatGoogleProxy.read(Message.self, for: account,
                        endpoint: "\(endpoint)/\(message.id)", query: [
                            "format": "metadata",
                            "metadataHeaders": "Subject",
                            "fields": "labelIds,payload(headers(name,value))",
                        ], transport: transport)
                    return (index, result)
                }
            }
            var receivedMetadata = false
            var subjects: [(Int, String)] = []
            for await (index, message) in group {
                guard let message else { continue }
                receivedMetadata = true
                guard let labels = message.labelIds, labels.contains("INBOX"), labels.contains("UNREAD"),
                      let subject = message.payload?.headers?.first(where: { $0.name.caseInsensitiveCompare("Subject") == .orderedSame })?.value
                else { continue }
                let title = MateHeartbeatText.oneLine(subject, limit: 140)
                if let line = line(subject: title, labels: labels) { subjects.append((index, line)) }
            }
            guard !Task.isCancelled, receivedMetadata else { return nil }
            return subjects.sorted { $0.0 < $1.0 }.prefix(MateHeartbeatContext.listLimit).map(\.1)
        }
    }

    private static let fetchLimit = 20
    private static let ignoredLabels: Set<String> = ["CATEGORY_PROMOTIONS", "CATEGORY_SOCIAL", "CATEGORY_FORUMS", "SPAM"]
    private static let actionPattern = #"(?i)\b(action (required|needed)|deadline|due|overdue|past due|expir\w*|payment|unpaid|invoice|fail(ed|ure|ing)|suspend\w*|final notice|reminder|renew\w*|going away|shut(ting)? down|last day|ends? (on|today|tomorrow|soon)|respond|reply|approv\w*|review requested|rejected|appointment|booking|interview|application|(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* \d{1,2}|\d{1,2} (jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*)\b"#

    /// The line an idea can come from, or nil for mail nobody has to act on.
    static func line(subject: String, labels: [String]) -> String? {
        guard !subject.isEmpty, ignoredLabels.isDisjoint(with: labels) else { return nil }
        guard labels.contains("CATEGORY_UPDATES") else { return subject }
        return subject.range(of: actionPattern, options: .regularExpression) != nil ? "Automated notice · \(subject)" : nil
    }

    private static func isMessageID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private struct MessageList: Decodable {
        struct Reference: Decodable {
            let id: String
            let threadId: String?
        }

        let messages: [Reference]?
    }

    private struct Message: Decodable, Sendable {
        struct Payload: Decodable, Sendable {
            struct Header: Decodable, Sendable {
                let name: String
                let value: String
            }

            let headers: [Header]?
        }

        let labelIds: [String]?
        let payload: Payload?
    }
}

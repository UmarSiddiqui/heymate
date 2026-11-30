import Foundation

/// Reads a bounded set of unread inbox subjects through the selected connection.
nonisolated enum MateHeartbeatGmail {
    static let toolkitSlug = "gmail"
    private static let endpoint = "https://gmail.googleapis.com/gmail/v1/users/me/messages"

    static func subjectLines(
        for account: MateHeartbeatGoogleProxy.Account,
        transport: @escaping MateHeartbeatGoogleProxy.Transport = { try await MateHeartbeatGoogleProxy.send($0) }
    ) async -> [String]? {
        guard let messages = await MateHeartbeatGoogleProxy.read(MessageList.self, for: account, endpoint: endpoint, query: [
            "q": "in:inbox is:unread",
            "maxResults": String(MateHeartbeatContext.listLimit),
            "fields": "messages(id,threadId)",
        ], transport: transport) else { return nil }

        var seenThreads = Set<String>()
        let recent = (messages.messages ?? []).prefix(MateHeartbeatContext.listLimit).filter { message in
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
                if !title.isEmpty { subjects.append((index, title)) }
            }
            guard !Task.isCancelled, receivedMetadata else { return nil }
            return subjects.sorted { $0.0 < $1.0 }.map(\.1)
        }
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

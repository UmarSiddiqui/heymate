import Foundation

enum ComposioAccountRouting {
    struct BoundAccount: Equatable {
        let actionIndex: Int
        let toolkit: String
        let id: String
        let label: String
    }

    struct Call {
        var arguments: [String: Any]
        var accounts: [BoundAccount] = []
        var actions: [String] = []
        var requiresAccountConfirmation = false

        func annotate(_ result: String) -> String {
            let identities = Array(Set(accounts.map(\.label))).sorted()
            guard !identities.isEmpty else { return result }
            let decoded = try? JSONSerialization.jsonObject(with: Data(result.utf8))
            if var object = (decoded as? [String: Any]) ?? (decoded as? [Any]).map({ ["results": $0 as Any] }) {
                object["heymate_accounts"] = identities
                object["heymate_account_by_action"] = Dictionary(uniqueKeysWithValues: accounts.map {
                    (String($0.actionIndex + 1), $0.label)
                })
                if let data = try? JSONSerialization.data(withJSONObject: object),
                   let text = String(data: data, encoding: .utf8) { return text }
            }
            return "Accounts used: \(identities.joined(separator: ", "))\n\n\(result)"
        }
    }

    struct SelectionError: LocalizedError {
        let errorDescription: String?
        init(_ description: String) { errorDescription = description }
    }

    static func bind(
        toolName: String,
        arguments: [String: Any],
        pinned: [String: [String]],
        defaults: [String: ComposioConnectionRecord],
        inventory: [String: [ComposioConnectedAccountSummary]],
        labels: [String: String]
    ) throws -> Call {
        var call = Call(arguments: arguments)
        let outer = toolName.components(separatedBy: "__").last?.uppercased() ?? ""
        if toolkit(for: outer) != nil {
            throw SelectionError("Use COMPOSIO_MULTI_EXECUTE_TOOL for this account-scoped action.")
        }
        guard outer == "COMPOSIO_MULTI_EXECUTE_TOOL" else { return call }
        guard var tools = arguments["tools"] as? [[String: Any]], !tools.isEmpty else {
            throw SelectionError("Provide a tool slug for each action.")
        }
        for index in tools.indices {
            guard let slug = (tools[index]["tool_slug"] ?? tools[index]["tool_name"] ?? tools[index]["slug"]) as? String else {
                throw SelectionError("Provide a tool slug for each action.")
            }
            guard let toolkit = Self.toolkit(for: slug) else {
                call.actions.append(ConnectorToolCallDescription.describeComposioSlug(slug, appNames: defaults.mapValues(\.displayName)))
                continue
            }
            guard let ids = pinned[toolkit], let selected = defaults[toolkit], !ids.isEmpty else {
                throw SelectionError("Connect an account in Integrations before using \(appName(toolkit)).")
            }
            func name(_ id: String) -> String {
                labels[id] ?? inventory[toolkit]?.first { $0.connectedAccountID == id }?.displayName
                    ?? (id == selected.connectedAccountID ? "Default account" : id)
            }
            let account: String
            let needsChoice = ids.count > 1 && ConnectorToolRisk.inferred(forToolNamed: slug, ceiling: .destructive) != .readOnly
            if let supplied = tools[index]["account"] {
                guard let requested = supplied as? String else {
                    throw SelectionError("Choose a connected \(appName(toolkit)) account.")
                }
                let normalized = requested.trimmingCharacters(in: .whitespacesAndNewlines)
                let matches = ids.filter { $0 == normalized || name($0).caseInsensitiveCompare(normalized) == .orderedSame }
                guard matches.count == 1, let match = matches.first else {
                    throw SelectionError("Ask which \(appName(toolkit)) account to use: \(ids.map(name).joined(separator: ", ")).")
                }
                account = match
            } else {
                guard !needsChoice else {
                    throw SelectionError("Ask which \(appName(toolkit)) account to use: \(ids.map(name).joined(separator: ", ")). Wait for the person's choice before retrying.")
                }
                account = selected.connectedAccountID
            }
            tools[index]["account"] = account
            call.requiresAccountConfirmation = call.requiresAccountConfirmation || needsChoice
            let label = "\(appName(toolkit)) (\(name(account)))"
            call.accounts.append(BoundAccount(actionIndex: index, toolkit: toolkit, id: account, label: label))
            let action = ConnectorToolCallDescription.sentence(from: String(slug.dropFirst(toolkit.count + 1)))
            call.actions.append("\(label): \(action)")
        }
        call.arguments["tools"] = tools
        return call
    }

    private static func toolkit(for slug: String) -> String? {
        ComposioConnectionsRuntime.multiAccountToolkits.first { slug.uppercased().hasPrefix($0.uppercased() + "_") }
    }

    private static func appName(_ toolkit: String) -> String {
        toolkit == "gmail" ? "Gmail" : "Google Calendar"
    }
}

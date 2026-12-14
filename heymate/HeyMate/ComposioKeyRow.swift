//
//  ComposioKeyRow.swift
//  HeyMate
//
//  The Composio key, entered and removed on the Integrations page itself.
//  Composio is the service that signs HeyMate in to web apps like Gmail
//  and Slack; the key never leaves this Mac.
//

import SwiftUI

struct ComposioKeyRow: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var composioConnections: ComposioConnectionsRuntime
    /// Field above its buttons, for narrow columns like the detail panel.
    private let stacksField: Bool

    @State private var composioStatusMessage: String?
    @State private var composioStatusTone: SettingsStatusTone = .neutral
    @State private var isSavingComposioAPIKey = false

    init(companionManager: CompanionManager, stacksField: Bool = false) {
        self.companionManager = companionManager
        self.stacksField = stacksField
        self.composioConnections = companionManager.composioConnections
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSecretKeyRow(
                title: "Composio API key",
                subtitle: "Signs HeyMate in to apps like Gmail and Slack. The free tier is enough.",
                item: nil,
                placeholder: "Composio API key",
                isStored: composioConnections.isConfigured,
                isBusy: isSavingComposioAPIKey,
                stacksField: stacksField,
                removalTitle: "Remove the Composio key?",
                removalMessage: "HeyMate deletes it from this Mac and signs out of Composio here. Apps connected through Composio stop working until you add a key again.",
                onSave: saveComposioAPIKey,
                onRemove: removeComposioAPIKey
            )

            if let composioStatusMessage, !isSavingComposioAPIKey {
                SettingsInlineHelp(composioStatusMessage, tone: composioStatusTone)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .settingsRowContentInsets()
            }
        }
    }

    private func saveComposioAPIKey(_ key: String) {
        guard let composioConnector = ConnectorCatalog.connector(withID: ComposioSessionStore.connectorID) else { return }

        ConnectorSecretStore.setSecret(key, forConnectorID: ComposioSessionStore.connectorID)
        ComposioSessionStore.clear()
        companionManager.connectorStore.setCustomLaunchCommand(nil, for: ComposioSessionStore.connectorID)
        composioStatusMessage = nil
        isSavingComposioAPIKey = true

        Task {
            // The key alone is enough to list and connect web apps, so show
            // them straight away instead of waiting for the tool server to
            // start (it can be slow or need Node first).
            await companionManager.composioToolkitDirectory.reload(apiKey: key)
            await companionManager.connectorRuntime.connect(composioConnector)
            let state = companionManager.connectorStore.connectionState(for: ComposioSessionStore.connectorID)
            switch state {
            case .connected:
                composioStatusMessage = "Ready. Web apps below can now connect."
                composioStatusTone = .positive
            case .needsAttention(let reason):
                composioStatusMessage = reason
                composioStatusTone = .attention
            default:
                composioStatusMessage = "Key saved."
                composioStatusTone = .neutral
            }
            isSavingComposioAPIKey = false
        }
    }

    /// Deletes the stored key and tears down the Tool Router session the
    /// same way disconnecting the Composio connector does. The key is never
    /// read back or logged.
    private func removeComposioAPIKey() {
        composioStatusMessage = nil
        guard let composioConnector = ConnectorCatalog.connector(withID: ComposioSessionStore.connectorID) else {
            ConnectorSecretStore.deleteSecret(forConnectorID: ComposioSessionStore.connectorID)
            ComposioSessionStore.clear()
            companionManager.connectorStore.setCustomLaunchCommand(nil, for: ComposioSessionStore.connectorID)
            composioStatusMessage = "Key removed."
            composioStatusTone = .neutral
            return
        }
        Task {
            await companionManager.connectorRuntime.disconnect(composioConnector)
            composioStatusMessage = "Key removed."
            composioStatusTone = .neutral
        }
    }
}

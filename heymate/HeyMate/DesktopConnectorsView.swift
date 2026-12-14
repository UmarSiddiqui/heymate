//
//  DesktopConnectorsView.swift
//  HeyMate
//
//  The connector catalog: everything HeyMate can reach, what it would be
//  allowed to do, and one control to turn it on.
//
//  A searchable, grouped app list: connected apps first, then available
//  apps. Account and connection controls stay with the app they affect;
//  advanced tool and approval settings expand inside the same row.
//

import AppKit
import SwiftUI

struct DesktopConnectorsView: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var store: ConnectorStore
    @ObservedObject var runtime: ConnectorRuntime
    @ObservedObject var composioConnections: ComposioConnectionsRuntime
    @ObservedObject var composioToolkitDirectory: ComposioToolkitDirectory

    static let composioGuideURL = URL(string: "https://sayheymate.com/blog/connect-gmail-slack-notion-composio")!

    @State private var searchText = ""
    @State private var detail: IntegrationDetail?
    @State private var isShowingWebSetup = false
    @State private var webSetupSuggestion: ContextualConnectorSuggestion?
    @State private var connectorAwaitingKeyEntry: Connector?
    @State private var connectorAwaitingCommandEntry: Connector?
    @State private var apiKeyDraft = ""
    @State private var launchCommandDraft = ""
    @State private var areMCPPresetsExpanded = false
    @State private var isShowingAPIContractHelp = false
    @State private var disconnectPrompt: DisconnectPrompt?
    @State private var commandRemovalPrompt: Connector?
    /// Nil until Calendar access is known; then whether a Google account's
    /// calendars are syncing into this Mac.
    @State private var googleAccountOnMac: Bool?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Integrations").font(DS.Fonts.pageTitle).foregroundStyle(DS.Colors.textPrimary)

                HStack(spacing: 10) {
                    searchField
                    Button("Add custom connector") { addCustomMCPServer() }
                        .dsCapsuleButtonStyle(.primary, height: 34)
                }
                appCatalog(connected: true)
                appCatalog(connected: false)
                if let failure = composioToolkitDirectory.loadFailureMessage {
                    Text(failure).font(DS.Fonts.caption).foregroundStyle(DS.Colors.warningText)
                }
                if !composioConnections.isConfigured { composioSetupCard() }
                moreSection
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(32)
            .padding(.trailing, detail == nil ? 0 : integrationDetailWidth)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .environment(\.integrationTilesCompact, compactTiles)
        .background(WorkspaceBackground())
        .overlay(alignment: .trailing) { detailOverlay }
        .animation(.easeOut(duration: 0.22), value: detail)
        .onChange(of: companionManager.contextualConnectorSetup, initial: true) { _, suggestion in
            guard suggestion != nil else { return }
            webSetupSuggestion = companionManager.consumeContextualConnectorSetup()
            isShowingWebSetup = true
        }
        // Drawn in the page, not as an AppKit sheet: a sheet on this
        // borderless panel washed the page in light grey and greyed out Done.
        .overlay {
            if isShowingWebSetup { webSetupOverlay }
        }
        .animation(.easeOut(duration: DS.Animation.fast), value: isShowingWebSetup)
        .sheet(item: $connectorAwaitingKeyEntry) { connector in
            apiKeySheet(for: connector).preferredColorScheme(.dark)
        }
        .sheet(item: $connectorAwaitingCommandEntry) { connector in
            launchCommandSheet(for: connector).preferredColorScheme(.dark)
        }
        .disclosureSound(isShowingAPIContractHelp, .sheet)
        .disclosureSound(connectorAwaitingKeyEntry != nil, .sheet)
        .disclosureSound(connectorAwaitingCommandEntry != nil, .sheet)
        .sheet(isPresented: $isShowingAPIContractHelp) {
            apiContractHelpSheet.preferredColorScheme(.dark)
        }
        .confirmationDialog(
            disconnectPrompt.map { "Disconnect \($0.name)?" } ?? "Disconnect?",
            isPresented: Binding(
                get: { disconnectPrompt != nil },
                set: { isPresented in
                    if !isPresented { disconnectPrompt = nil }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive) {
                let prompt = disconnectPrompt
                disconnectPrompt = nil
                switch prompt?.kind {
                case .connector(let connector):
                    Task { await runtime.disconnect(connector) }
                case .composio(let slug, _, let accountID):
                    Task { await composioConnections.disconnect(slug, accountID: accountID) }
                case nil:
                    break
                }
            }
            Button("Cancel", role: .cancel) { disconnectPrompt = nil }
        } message: {
            Text("This disconnects the selected connection from HeyMate.")
        }
        .confirmationDialog(
            commandRemovalPrompt.map { "Remove the command for \($0.displayName)?" } ?? "Remove the command?",
            isPresented: Binding(
                get: { commandRemovalPrompt != nil },
                set: { isPresented in
                    if !isPresented { commandRemovalPrompt = nil }
                }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove command", role: .destructive) {
                let connector = commandRemovalPrompt
                commandRemovalPrompt = nil
                if let connector {
                    removeCustomMCPCommand(connector)
                }
            }
            Button("Cancel", role: .cancel) { commandRemovalPrompt = nil }
        } message: {
            Text("HeyMate will disconnect it and forget this command on this Mac.")
        }
        .task {
            await composioToolkitDirectory.loadDefaultPage(apiKey: composioConnections.apiKey)
            await composioConnections.revalidate()
        }
        .onChange(of: searchText) { _, newValue in
            composioToolkitDirectory.search(newValue, apiKey: composioConnections.apiKey)
        }
    }

    @ViewBuilder
    private func appCatalog(connected: Bool) -> some View {
        let native = filteredConnectors(ConnectorCatalog.appleNativeConnectors + ConnectorCatalog.localCLIConnectors)
            .filter { store.connectionState(for: $0.id).isConnected == connected }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        let web = visibleComposioToolkits
            .filter { composioConnections.state(for: $0.slug).isConnected == connected }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !native.isEmpty || !web.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(connected ? "CONNECTED" : "AVAILABLE")
                    .font(DS.Fonts.sectionLabel).tracking(1)
                    .foregroundStyle(DS.Colors.textTertiary)
                    .padding(.leading, 4)
                LazyVGrid(columns: tileColumns, spacing: compactTiles ? 6 : 12) {
                    ForEach(native) { connector in
                        nativeTile(connector)
                    }
                    ForEach(web) { toolkit in
                        webTile(toolkit)
                    }
                }
            }
        } else if !connected {
            if composioToolkitDirectory.isLoading {
                ProgressView("Loading apps…").controlSize(.small)
            } else if !searchText.isEmpty,
                      filteredConnectors(ConnectorCatalog.appleNativeConnectors + ConnectorCatalog.localCLIConnectors).isEmpty,
                      visibleComposioToolkits.isEmpty {
                DesktopEmptyState(symbolName: "magnifyingglass", title: "No matches", message: "Try another app name.")
            }
        }
    }

    // MARK: Tiles and detail

    private func nativeTile(_ connector: Connector) -> some View {
        let state = store.connectionState(for: connector.id)
        let record = store.record(for: connector.id)
        let showsPolicy = state.isConnected && connector.transport != .appleNative
        return IntegrationTile(
            name: connector.displayName, summary: connector.summary,
            status: IntegrationStatus.of(state),
            policy: showsPolicy ? record.approvalPolicy.tileName : nil,
            isSelected: detail == .native(connector.id),
            onConnect: state.isConnected || state == .connecting ? nil : { connect(connector) },
            open: { detail = .native(connector.id) }
        ) {
            IntegrationSymbolIcon(symbolName: connector.symbolName, size: tileIconSize)
        }
    }

    private func webTile(_ toolkit: ComposioToolkit) -> some View {
        let state = composioConnections.state(for: toolkit.slug)
        return IntegrationTile(
            name: toolkit.name,
            summary: toolkit.description.isEmpty ? "Connect this app to HeyMate." : toolkit.description,
            status: IntegrationStatus.of(state),
            policy: nil,
            isSelected: detail == .web(toolkit.slug),
            onConnect: state.isConnected || state == .connecting ? nil : { connectWeb(toolkit) },
            open: { detail = .web(toolkit.slug) }
        ) {
            // The tile already shows the status, so no second dot on the logo.
            ComposioToolkitLogoView(toolkit: toolkit, size: tileIconSize)
        }
    }

    private func connectWeb(_ toolkit: ComposioToolkit, replacing: Bool = false) {
        if composioConnections.isConfigured {
            Task { await composioConnections.connect(toolkit, replacingAccount: replacing) }
        } else { isShowingWebSetup = true }
    }

    /// With the detail panel open the page keeps only a narrow column, so
    /// tiles become one-line rows instead of a squeezed single-column grid.
    private var compactTiles: Bool { detail != nil }
    private var tileIconSize: CGFloat { compactTiles ? 32 : 48 }
    private var tileColumns: [GridItem] {
        compactTiles ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 196), spacing: 12)]
    }

    private var moreSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("MORE")
                .font(DS.Fonts.sectionLabel).tracking(1)
                .foregroundStyle(DS.Colors.textTertiary)
                .padding(.leading, 4)
            LazyVGrid(columns: tileColumns, spacing: compactTiles ? 6 : 12) {
                IntegrationTile(name: "Google accounts on this Mac",
                                summary: "Gmail and Google Calendar through Mail and Calendar, free.",
                                status: nil, policy: nil, isSelected: detail == .google,
                                onConnect: nil, open: { detail = .google }) {
                    IntegrationSymbolIcon(symbolName: "person.crop.circle.badge.checkmark", size: tileIconSize)
                }
                IntegrationTile(name: "Custom tools", summary: "Your own MCP servers and commands.",
                                status: nil, policy: nil, isSelected: detail == .custom,
                                onConnect: nil, open: { detail = .custom }) {
                    IntegrationSymbolIcon(symbolName: "hammer", size: tileIconSize)
                }
                IntegrationTile(name: "Composio key",
                                summary: "Signs HeyMate in to apps like Gmail and Slack. The free tier is enough.",
                                status: composioConnections.isConfigured ? .init(text: "Saved", color: DS.Colors.success) : .init(text: "Not set", color: DS.Colors.textTertiary),
                                policy: nil, isSelected: detail == .composioKey,
                                onConnect: nil, open: { detail = .composioKey }) {
                    IntegrationSymbolIcon(symbolName: "key", size: tileIconSize)
                }
            }
        }
    }

    @ViewBuilder
    private var detailOverlay: some View {
        if let detail {
            IntegrationDetailPanel(onClose: { self.detail = nil }) { detailContent(detail) }
                .id(detail)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func detailContent(_ detail: IntegrationDetail) -> some View {
        switch detail {
        case .native(let id):
            if let connector = (ConnectorCatalog.appleNativeConnectors + ConnectorCatalog.localCLIConnectors).first(where: { $0.id == id }) {
                NativeIntegrationDetail(
                    connector: connector, state: store.connectionState(for: connector.id),
                    record: store.record(for: connector.id),
                    onConnect: { connect(connector) }, onDisconnect: { requestDisconnect(connector) },
                    onChangePolicy: { store.setApprovalPolicy($0, for: connector.id) },
                    onAddKey: { beginKeyEntry(for: connector) },
                    showsReplaceKey: showsReplaceKey(for: connector)
                )
            }
        case .web(let slug):
            if let toolkit = (visibleComposioToolkits + composioToolkitDirectory.toolkits).first(where: { $0.slug == slug }) {
                VStack(alignment: .leading, spacing: 18) {
                    IntegrationDetailHeader(name: toolkit.name,
                                            status: IntegrationStatus.of(composioConnections.state(for: toolkit.slug))) {
                        ComposioToolkitLogoView(toolkit: toolkit, size: 60)
                    }
                    ComposioToolkitCard(
                        toolkit: toolkit, state: composioConnections.state(for: toolkit.slug),
                        onConnect: { connectWeb(toolkit) },
                        onDisconnect: { requestComposioDisconnect(toolkit) },
                        accounts: composioConnections.availableAccounts[toolkit.slug] ?? [],
                        selectedAccountID: composioConnections.records[toolkit.slug]?.connectedAccountID,
                        onSelectAccount: { account in Task { await composioConnections.selectAccount(account) } },
                        accountLabels: composioConnections.accountLabels,
                        onLabelAccount: { account, label in composioConnections.setLabel(label, for: account) },
                        onDisconnectAccount: { account in
                            disconnectPrompt = .init(kind: .composio(slug: toolkit.slug,
                                name: "\(toolkit.name) · \(composioConnections.label(for: account))",
                                accountID: account.connectedAccountID))
                        },
                        onReconnect: { connectWeb(toolkit, replacing: true) }
                    )
                    .background(DS.Colors.surface1, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    IntegrationFloorNote()
                }
            }
        case .google:
            VStack(alignment: .leading, spacing: 18) {
                IntegrationDetailHeader(name: "Google accounts on this Mac", status: nil) {
                    IntegrationSymbolIcon(symbolName: "person.crop.circle.badge.checkmark", size: 60)
                }
                googleAccountCard
            }
        case .custom:
            VStack(alignment: .leading, spacing: 18) {
                IntegrationDetailHeader(name: "Custom tools", status: nil) {
                    IntegrationSymbolIcon(symbolName: "hammer", size: 60)
                }
                customSection
            }
        case .composioKey:
            VStack(alignment: .leading, spacing: 18) {
                IntegrationDetailHeader(name: "Composio key", status: nil) {
                    IntegrationSymbolIcon(symbolName: "key", size: 60)
                }
                composioKeySection
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(DS.Fonts.sectionLabel)
                .foregroundColor(DS.Colors.textTertiary)
            TextField("Search integrations", text: $searchText)
                .textFieldStyle(.plain)
                .font(DS.Fonts.body)
                .frame(maxWidth: .infinity)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(DS.Fonts.caption)
                        .foregroundColor(DS.Colors.textTertiary)
                        .dsIconHitArea()
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .fill(DS.Colors.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
    }

    private var webSetupOverlay: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { closeWebSetup() }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(webSetupSuggestion.map { "Connect \($0.toolkitName)" } ?? "Connect web apps")
                        .font(DS.Fonts.title)
                        .foregroundStyle(DS.Colors.textPrimary)
                    Spacer()
                    Button("Done") { closeWebSetup() }
                        .dsCapsuleButtonStyle(.secondary)
                        .keyboardShortcut(.cancelAction)
                }
                composioSetupCard(toolkitName: webSetupSuggestion?.toolkitName)
                if let webSetupSuggestion { contextualSignIn(for: webSetupSuggestion) }
            }
            .padding(22)
            .frame(width: 520)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                    .fill(DS.Colors.surface1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                    .strokeBorder(DS.Colors.borderSubtle)
            )
            .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
            .accessibilityAddTraits(.isModal)
        }
        .transition(.opacity)
        .environment(\.colorScheme, .dark)
    }

    private func closeWebSetup() {
        isShowingWebSetup = false
        webSetupSuggestion = nil
    }

    private func composioSetupCard(toolkitName: String? = nil) -> some View {
        DesktopCard(
            title: toolkitName.map { "Set up \($0)" } ?? "More integrations (optional)",
            footnote: "Mac apps like Calendar and Notes never need this. It is only for web apps."
        ) {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.3x3.topleft.filled")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 38, height: 38)
                    .background(DS.Colors.surface3, in: RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(toolkitName.map { "Connect \($0) with Composio" } ?? "Want Gmail, Slack, Notion, and more?")
                        .font(DS.Fonts.headline)
                    Text("Paste a free Composio key below. Your app logins stay with Composio.")
                        .font(DS.Fonts.caption)
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Link(destination: Self.composioGuideURL) {
                        HStack(spacing: 4) {
                            Text("See how to set it up")
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                        }
                    }
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundStyle(DS.Colors.accentText)
                    .pointerCursor()
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            ComposioKeyRow(companionManager: companionManager)
                .padding(.top, 10)
        }
    }

    @ViewBuilder
    private func contextualSignIn(for suggestion: ContextualConnectorSuggestion) -> some View {
        let state = composioConnections.state(for: suggestion.toolkitSlug)
        if state.isConnected {
            Label("\(suggestion.toolkitName) connected", systemImage: "checkmark.circle")
                .font(DS.Fonts.control)
        } else if state == .connecting {
            Label((composioConnections.signInStage(for: suggestion.toolkitSlug) ?? .preparing).message, systemImage: "link")
                .font(DS.Fonts.control)
            if composioConnections.canStopWaitingForSignIn(suggestion.toolkitSlug) {
                Button("Stop waiting") {
                    composioConnections.stopWaitingForSignIn(suggestion.toolkitSlug)
                }
                .dsCapsuleButtonStyle(.quiet)
            }
        } else {
            if case .needsAttention(let reason) = state {
                SettingsInlineHelp(reason, tone: .attention)
            }
            Button(state == .notConnected ? "Continue to sign-in" : "Retry sign-in") {
                Task { await composioConnections.connect(suggestion.toolkit) }
            }
            .dsCapsuleButtonStyle(.primary)
            .disabled(!composioConnections.isConfigured || !store.connectionState(for: ComposioSessionStore.connectorID).isConnected)
        }
    }

    /// The saved Composio key, changed or removed right here. Before one
    /// is saved, the setup card above holds the field instead.
    @ViewBuilder
    private var composioKeySection: some View {
        if composioConnections.isConfigured {
            VStack(alignment: .leading, spacing: 10) {
                ComposioKeyRow(companionManager: companionManager, stacksField: true)
                    .dsSurface(.row)
            }
        }
    }

    private var visibleComposioToolkits: [ComposioToolkit] {
        let offered = IntegrationOverlap.webAppsToList(
            composioToolkitDirectory.toolkits,
            connectedLocalNames: store.activeConnectors.map(\.displayName),
            isConnectedOnWeb: { composioConnections.state(for: $0).isConnected }
        )
        return offered
    }

    /// Gmail and Google Calendar the free way: the user adds Google to
    /// macOS once, and HeyMate reads it through Mail and Calendar. See
    /// `MacAccountContext`.
    private var googleAccountCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 38, height: 38)
                .background(DS.Colors.surface3, in: RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("Gmail and Google Calendar")
                    .font(DS.Fonts.headline)
                    .foregroundColor(DS.Colors.textPrimary)
                Text(googleAccountDetail)
                    .font(DS.Fonts.caption)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if googleAccountOnMac == true {
                Label("On this Mac", systemImage: "checkmark.circle.fill")
                    .font(DS.Fonts.statusWord)
                    .foregroundColor(DS.Colors.success)
            } else {
                Button("Add Google account") {
                    MacAccountContext.openInternetAccountsSettings()
                }
                .buttonStyle(DSPrimaryButtonStyle())
            }
        }
        .padding(12)
        .dsCard()
        .onAppear { googleAccountOnMac = MacAccountContext.hasGoogleCalendarAccount() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            googleAccountOnMac = MacAccountContext.hasGoogleCalendarAccount()
        }
    }

    private var googleAccountDetail: String {
        if googleAccountOnMac == true {
            return "Your Google account syncs into Calendar and Mail. Turn those on below and ask about your schedule or inbox."
        }
        return "Add Google once in System Settings → Internet Accounts, then turn on Calendar and Mail below. Free, no key, and HeyMate never holds your Google password."
    }

    @ViewBuilder
    private var customSection: some View {
        let customMCPConnector = ConnectorCatalog.connector(withID: "mcp-custom")
        let presetConnectors = filteredConnectors(
            ConnectorCatalog.mcpConnectors.filter {
                $0.id != ComposioSessionStore.connectorID && $0.id != "mcp-custom"
            }
        )

        let primaryNeedsCommand = customMCPConnector.map { !shouldListCustomMCP(id: $0.id) } ?? true
        let savedCustomServers = listedCustomMCPConnectors

        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(title: "Custom")

            // Stacked: the detail panel is too narrow for two cards side by
            // side (the HTTP API badge wrapped one letter group per line).
            VStack(alignment: .leading, spacing: 10) {
                if customMCPConnector != nil {
                    CustomIntegrationChoiceCard(
                        symbolName: "cable.connector",
                        title: "MCP server",
                        detail: "Add a local command or remote MCP URL. HeyMate discovers its tools before connecting.",
                        actionTitle: primaryNeedsCommand ? "Add MCP" : "Add another MCP server",
                        isEnabled: true,
                        action: { addCustomMCPServer() }
                    )
                }

                CustomIntegrationChoiceCard(
                    symbolName: "curlybraces.square",
                    title: "HTTP API",
                    detail: "An API needs an OpenAPI schema and explicit authentication mapping before it can become safe agent tools.",
                    actionTitle: "Requirements",
                    isEnabled: false,
                    action: { isShowingAPIContractHelp = true }
                )
            }

            if !savedCustomServers.isEmpty {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 340), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(savedCustomServers) { connector in
                        ConnectorCard(
                            connector: connector,
                            state: store.connectionState(for: connector.id),
                            record: store.record(for: connector.id),
                            onConnect: { connect(connector) },
                            onDisconnect: { requestDisconnect(connector) },
                            onChangePolicy: { store.setApprovalPolicy($0, for: connector.id) },
                            onAddKey: { beginKeyEntry(for: connector) },
                            onEditCommand: { beginLaunchCommandEntry(for: connector) },
                            onRemoveCommand: { commandRemovalPrompt = connector },
                            showsReplaceKey: showsReplaceKey(for: connector)
                        )
                    }
                }
            }

            if !presetConnectors.isEmpty {
                DisclosureGroup(isExpanded: $areMCPPresetsExpanded.withDisclosureSound()) {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 340), spacing: 12)],
                        spacing: 12
                    ) {
                        ForEach(presetConnectors) { connector in
                            ConnectorCard(
                                connector: connector,
                                state: store.connectionState(for: connector.id),
                                record: store.record(for: connector.id),
                                onConnect: { connect(connector) },
                                onDisconnect: { requestDisconnect(connector) },
                                onChangePolicy: { store.setApprovalPolicy($0, for: connector.id) },
                                onAddKey: { beginKeyEntry(for: connector) },
                                showsReplaceKey: showsReplaceKey(for: connector)
                            )
                        }
                    }
                    .padding(.top, 10)
                } label: {
                    Text("MCP presets")
                        .font(DS.Fonts.sectionLabel)
                        .foregroundColor(DS.Colors.textSecondary)
                }
                .disclosureGroupStyle(.ds)
            }
        }
    }

    private var apiContractHelpSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("HTTP APIs need a contract", systemImage: "curlybraces.square")
                .font(DS.Fonts.title)

            Text("A base URL and key don't say what an API can do, so HeyMate won't guess.")
                .font(DS.Fonts.body)
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 7) {
                requirementRow("OpenAPI 3 schema", detail: "Defines operations and parameters.")
                requirementRow("Authentication header", detail: "Stored privately on this Mac.")
                requirementRow("Risk review", detail: "Writes, sends, and deletes stay approval-gated.")
            }

            Text("For now, connect an MCP server that wraps your API.")
                .font(DS.Fonts.caption)
                .foregroundColor(DS.Colors.warningText)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Done") { isShowingAPIContractHelp = false }
                    .buttonStyle(DSPrimaryButtonStyle())
            }
        }
        .padding(22)
        .frame(width: 470)
    }

    private func requirementRow(_ title: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark.circle")
                .foregroundColor(DS.Colors.info)
            Text(title)
                .font(DS.Fonts.headline)
            Text(detail)
                .font(DS.Fonts.caption)
                .foregroundColor(DS.Colors.textTertiary)
        }
    }

    private func filteredConnectors(_ connectors: [Connector]) -> [Connector] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return connectors }
        let matchingIDs = Set(ConnectorCatalog.search(trimmed).map(\.id))
        return connectors.filter { matchingIDs.contains($0.id) }
    }

    private func sectionHeader(title: String) -> some View {
        Text(title)
            .font(DS.Fonts.title)
            .foregroundColor(DS.Colors.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func connect(_ connector: Connector) {
        if ConnectorCatalog.isUserSuppliedMCPID(connector.id),
           store.record(for: connector.id).customLaunchCommand?.isEmpty != false {
            beginLaunchCommandEntry(for: connector)
            return
        }
        // MCP servers commonly need a key before they will even start, so
        // ask for it up front rather than letting the handshake fail.
        let needsKeyFirst = connector.transport == .apiKey
            || (connector.transport == .mcp && Self.mcpConnectorsRequiringKey.contains(connector.id))
        if needsKeyFirst, !ConnectorSecretStore.hasSecret(forConnectorID: connector.id) {
            beginKeyEntry(for: connector)
            return
        }
        Task { await runtime.connect(connector) }
    }

    private func showsReplaceKey(for connector: Connector) -> Bool {
        connector.transport == .apiKey || Self.mcpConnectorsRequiringKey.contains(connector.id)
    }

    private func beginKeyEntry(for connector: Connector) {
        apiKeyDraft = ""
        connectorAwaitingKeyEntry = connector
    }

    private func requestDisconnect(_ connector: Connector) {
        disconnectPrompt = DisconnectPrompt(kind: .connector(connector))
    }

    private func requestComposioDisconnect(_ toolkit: ComposioToolkit) {
        disconnectPrompt = DisconnectPrompt(kind: .composio(slug: toolkit.slug, name: toolkit.name,
            accountID: composioConnections.records[toolkit.slug]?.connectedAccountID))
    }

    private func beginLaunchCommandEntry(for connector: Connector) {
        launchCommandDraft = store.record(for: connector.id).customLaunchCommand ?? ""
        connectorAwaitingCommandEntry = connector
    }

    /// The first server occupies `mcp-custom`. Once that command is saved,
    /// another tap mints `mcp-custom-` plus a UUID and opens the same sheet.
    private func addCustomMCPServer() {
        if let primary = ConnectorCatalog.connector(withID: ConnectorCatalog.customMCPConnectorID),
           !shouldListCustomMCP(id: primary.id) {
            beginLaunchCommandEntry(for: primary)
            return
        }
        let identifier = ConnectorCatalog.additionalCustomMCPIDPrefix + UUID().uuidString
        let connector = ConnectorCatalog.userSuppliedMCPConnector(
            id: identifier,
            displayName: "Custom MCP server"
        )
        beginLaunchCommandEntry(for: connector)
    }

    private func removeCustomMCPCommand(_ connector: Connector) {
        Task {
            await runtime.disconnect(connector)
            store.setCustomLaunchCommand(nil, for: connector.id)
            if ConnectorCatalog.isAdditionalCustomMCPID(connector.id) {
                store.removeAdditionalCustomMCP(connectorID: connector.id)
            }
        }
    }

    private var listedCustomMCPConnectors: [Connector] {
        var listed: [Connector] = []
        if shouldListCustomMCP(id: ConnectorCatalog.customMCPConnectorID) {
            let primary = presentedCustomMCP(id: ConnectorCatalog.customMCPConnectorID)
            if matchesCustomMCPSearch(primary) {
                listed.append(primary)
            }
        }
        let additional = store.additionalCustomMCPConnectors()
            .filter { shouldListCustomMCP(id: $0.id) && matchesCustomMCPSearch($0) }
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
        return listed + additional
    }

    private func presentedCustomMCP(id: String) -> Connector {
        let command = store.record(for: id).customLaunchCommand
        return ConnectorCatalog.userSuppliedMCPConnector(
            id: id,
            displayName: ConnectorCatalog.displayName(forCustomLaunchCommand: command),
            summary: command
        )
    }

    private func shouldListCustomMCP(id: String) -> Bool {
        let record = store.record(for: id)
        if record.customLaunchCommand?.isEmpty == false { return true }
        if record.isEnabled { return true }
        if record.lastErrorMessage?.isEmpty == false { return true }
        return store.connectionState(for: id) != .notConnected
    }

    private func matchesCustomMCPSearch(_ connector: Connector) -> Bool {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let command = store.record(for: connector.id).customLaunchCommand ?? ""
        let haystack = [connector.displayName, connector.summary, command].joined(separator: " ")
        return haystack.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Servers whose published packages exit immediately without a key.
    static let mcpConnectorsRequiringKey: Set<String> = [
        "mcp-brave-search"
    ]

    // MARK: API key sheet

    private func apiKeySheet(for connector: Connector) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect \(connector.displayName)")
                .font(DS.Fonts.title)

            Text("Kept on this Mac and sent only to this server.")
                .font(DS.Fonts.body)
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            SecureField("API key", text: $apiKeyDraft)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Cancel") { connectorAwaitingKeyEntry = nil }
                    .buttonStyle(DSSecondaryButtonStyle())
                Button("Save and connect") {
                    let trimmedKey = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedKey.isEmpty else { return }
                    ConnectorSecretStore.setSecret(trimmedKey, forConnectorID: connector.id)
                    apiKeyDraft = ""
                    connectorAwaitingKeyEntry = nil
                    Task { await runtime.connect(connector) }
                }
                .buttonStyle(DSPrimaryButtonStyle())
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 440)
    }

    private func launchCommandSheet(for connector: Connector) -> some View {
        let savedCommand = store.record(for: connector.id).customLaunchCommand ?? ""
        let isEditing = !savedCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 14) {
            Text(isEditing ? "Edit MCP server" : "Add custom MCP server")
                .font(DS.Fonts.title)
            Text("Paste a local launch command or remote MCP URL. HeyMate discovers its tools before marking it connected.")
                .font(DS.Fonts.body)
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("npx -y package-name or https://…", text: $launchCommandDraft)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") {
                    launchCommandDraft = ""
                    connectorAwaitingCommandEntry = nil
                }
                .buttonStyle(DSSecondaryButtonStyle())
                Button("Save and connect") {
                    let command = launchCommandDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !command.isEmpty else { return }
                    store.setCustomLaunchCommand(command, for: connector.id)
                    launchCommandDraft = ""
                    connectorAwaitingCommandEntry = nil
                    Task { await runtime.connect(connector) }
                }
                .buttonStyle(DSPrimaryButtonStyle())
                .disabled(launchCommandDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 500)
        .onAppear {
            if launchCommandDraft.isEmpty, !savedCommand.isEmpty {
                launchCommandDraft = savedCommand
            }
        }
    }
}

private struct DisconnectPrompt: Identifiable {
    enum Kind {
        case connector(Connector)
        case composio(slug: String, name: String, accountID: String?)
    }

    let id = UUID()
    let kind: Kind

    var name: String {
        switch kind {
        case .connector(let connector):
            return connector.displayName
        case .composio(_, let name, _):
            return name
        }
    }
}

// MARK: - Native app connection card

/// Native apps use the same short connection treatment as hosted apps. Their
/// per-action permission rules remain enforced by the tool runtime; showing
/// the full MCP/CLI policy surface here made this simple opt-in needlessly tall.
private struct NativeAppConnectionCard: View {
    let connector: Connector
    let state: ConnectorConnectionState
    let onConnect: () -> Void
    let onDisconnect: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: connector.symbolName)
                .font(DS.Fonts.title)
                .foregroundColor(DS.Colors.textPrimary)
                .frame(width: 38, height: 38)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.large, style: .continuous)
                        .fill(DS.Colors.surface3)
                )
                .cueMotion(.levelUp, subject: connector.id, anchor: .bottom)

            VStack(alignment: .leading, spacing: 3) {
                Text(connector.displayName)
                    .font(DS.Fonts.headline)
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)
                Text(connector.summary)
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(2)
                if state.isConnected || state != .notConnected {
                    Text(nativeAppStatus).font(DS.Fonts.caption).foregroundStyle(state.tintColor)
                }
            }

            Spacer(minLength: 6)

            if state.isConnected {
                Button("Disconnect", action: onDisconnect)
                    .buttonStyle(ToolkitCardButtonStyle(prominence: .secondary))
            } else if state == .connecting {
                ProgressView().controlSize(.small)
            } else {
                Button(state == .notConnected ? "Connect" : "Retry", action: onConnect)
                    .buttonStyle(ToolkitCardButtonStyle(prominence: .primary))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHovered ? Color.white.opacity(0.025) : Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DS.Colors.borderSubtle).frame(height: 1).padding(.leading, 67)
        }
        .animation(accessibilityReduceMotion ? nil : DS.Animation.controlSpring, value: isHovered)
        .onHover { isHovered = $0 }
    }

    private var nativeAppStatus: String {
        switch state {
        case .notConnected:
            return "Not connected"
        case .connecting:
            return "Connecting…"
        case .connected:
            return "Connected"
        case .needsAttention(let reason):
            return reason
        }
    }
}

// MARK: - Card

private struct ConnectorCard: View {
    let connector: Connector
    let state: ConnectorConnectionState
    let record: ConnectorRecord
    let onConnect: () -> Void
    let onDisconnect: () -> Void
    let onChangePolicy: (ConnectorApprovalPolicy) -> Void
    let onAddKey: () -> Void
    var onEditCommand: (() -> Void)? = nil
    var onRemoveCommand: (() -> Void)? = nil
    var showsReplaceKey: Bool = false

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 13) {
                Image(systemName: connector.symbolName)
                    .font(.system(size: 20)).foregroundStyle(DS.Colors.textPrimary)
                    .frame(width: 38, height: 38)
                    .background(DS.Colors.surface3, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(connector.displayName).font(DS.Fonts.headline).foregroundStyle(DS.Colors.textPrimary)
                        if state.isConnected {
                            Circle().fill(DS.Colors.success).frame(width: 5, height: 5)
                            Text("Connected").font(DS.Fonts.caption).foregroundStyle(DS.Colors.success)
                        }
                    }
                    Text(connector.summary).font(DS.Fonts.body)
                        .foregroundStyle(DS.Colors.textSecondary).lineLimit(2)
                }
                Spacer(minLength: 6)
                if state.isConnected {
                    Button("Disconnect", action: onDisconnect)
                        .buttonStyle(ToolkitCardButtonStyle(prominence: .secondary))
                } else if case .connecting = state {
                    ProgressView().controlSize(.small)
                } else {
                    Button(state == .notConnected ? "Connect" : "Retry", action: onConnect)
                        .buttonStyle(ToolkitCardButtonStyle(prominence: .primary))
                }
            }
            if let errorMessage = record.lastErrorMessage, record.isEnabled {
                Text(errorMessage).font(DS.Fonts.caption).foregroundStyle(DS.Colors.warningText)
                    .padding(.leading, 51)
            }
            if state.isConnected || onEditCommand != nil {
                DisclosureGroup("Connection settings") {
                    capabilityChips.padding(.top, 6)
                    riskBadge
                    footer
                    if onEditCommand != nil || onRemoveCommand != nil { commandActions }
                }
                .disclosureGroupStyle(.ds)
                .font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
                .padding(.leading, 51)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(DS.Colors.surface1)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DS.Colors.borderSubtle).frame(height: 1).padding(.leading, 67)
        }
    }

    private var riskBadge: some View {
        Text(connector.maximumRisk.displayName)
            .font(DS.Fonts.micro)
            .tracking(0.3)
            .foregroundColor(connector.maximumRisk.tintColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(connector.maximumRisk.tintColor.opacity(0.13))
            )
            .help("The most sensitive thing this connector's tools can do.")
    }

    private var capabilityChips: some View {
        HStack(spacing: 5) {
            ForEach(connector.capabilities.prefix(3), id: \.self) { capability in
                Text(capability)
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous).fill(DS.Colors.surface3)
                    )
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Label(connector.transport.displayName, systemImage: transportSymbolName)
                .font(DS.Fonts.micro)
                .foregroundColor(DS.Colors.textTertiary)
                .labelStyle(.titleAndIcon)

            Spacer(minLength: 0)

            if state.isConnected {
                Menu {
                    ForEach(ConnectorApprovalPolicy.allCases, id: \.self) { policy in
                        Button {
                            onChangePolicy(policy)
                        } label: {
                            if policy == record.approvalPolicy {
                                Label(policy.displayName, systemImage: "checkmark")
                            } else {
                                Text(policy.displayName)
                            }
                        }
                    }
                } label: {
                    Text(record.approvalPolicy.displayName)
                        .font(DS.Fonts.micro)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .pointerCursor()
                .help("When this connector needs your approval. Sends and deletions always ask, whatever you pick.")

                if showsReplaceKey {
                    Button("Replace key", action: onAddKey)
                        .buttonStyle(DSTertiaryButtonStyle())
                }

                Button("Disconnect", action: onDisconnect)
                    .buttonStyle(DSTertiaryButtonStyle())
            } else if case .connecting = state {
                ProgressView().controlSize(.small)
            } else {
                // Key-only connectors get an explicit entry point. MCP
                // servers that need a key are handled by the parent's
                // connect path, which opens the same sheet on demand.
                if connector.transport == .apiKey {
                    Button(
                        ConnectorSecretStore.hasSecret(forConnectorID: connector.id) ? "Change key" : "Add key",
                        action: onAddKey
                    )
                    .buttonStyle(DSSecondaryButtonStyle())
                }
                Button(state == .notConnected ? "Connect" : "Retry", action: onConnect)
                    .buttonStyle(DSPrimaryButtonStyle())
            }
        }
    }

    private var commandActions: some View {
        HStack(spacing: 8) {
            if let onEditCommand {
                Button("Edit command", action: onEditCommand)
                    .buttonStyle(DSTertiaryButtonStyle())
            }
            if let onRemoveCommand {
                Button("Remove command", action: onRemoveCommand)
                    .buttonStyle(DSTertiaryButtonStyle())
            }
            Spacer(minLength: 0)
        }
    }

    private var transportSymbolName: String {
        switch connector.transport {
        case .appleNative: return "lock.shield"
        case .localCLI: return "terminal"
        case .mcp: return "cable.connector"
        case .apiKey: return "key"
        }
    }
}

// MARK: - Composio app card

private struct ComposioToolkitCard: View {
    let toolkit: ComposioToolkit
    let state: ComposioConnectionState
    let onConnect: () -> Void
    let onDisconnect: () -> Void
    let accounts: [ComposioConnectedAccountSummary]
    let selectedAccountID: String?
    let onSelectAccount: (ComposioConnectedAccountSummary) -> Void
    let accountLabels: [String: String]
    let onLabelAccount: (ComposioConnectedAccountSummary, String?) -> Void
    let onDisconnectAccount: (ComposioConnectedAccountSummary) -> Void
    let onReconnect: () -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 13) {
                ComposioToolkitLogoView(toolkit: toolkit, isConnected: state.isConnected)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(toolkit.name).font(DS.Fonts.headline).foregroundStyle(DS.Colors.textPrimary)
                        if state.isConnected {
                            Circle().fill(DS.Colors.success).frame(width: 5, height: 5)
                            Text("Connected").font(DS.Fonts.caption).foregroundStyle(DS.Colors.success)
                        }
                    }
                    Text(toolkit.description.isEmpty ? "Connect this app to HeyMate." : toolkit.description)
                        .font(DS.Fonts.body).foregroundStyle(DS.Colors.textSecondary).lineLimit(2)
                    if case .needsAttention(let reason) = state {
                        Text(reason).font(DS.Fonts.caption).foregroundStyle(DS.Colors.warningText)
                    }
                }
                Spacer(minLength: 6)
                if state == .connecting {
                    ProgressView().controlSize(.small)
                } else if !state.isConnected {
                    Button(state.needsAttention ? "Reconnect" : "Connect", action: onConnect)
                        .buttonStyle(ToolkitCardButtonStyle(prominence: .primary))
                }
            }
            if ComposioConnectionsRuntime.multiAccountToolkits.contains(toolkit.slug), !accounts.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(accounts, id: \.connectedAccountID) { account in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(accountLabels[account.connectedAccountID] ?? account.displayName)
                                    .font(DS.Fonts.headline)
                                if accountLabels[account.connectedAccountID] != nil {
                                    Text(account.displayName).font(DS.Fonts.caption)
                                        .foregroundStyle(DS.Colors.textSecondary)
                                }
                            }
                            Spacer()
                            if selectedAccountID == account.connectedAccountID, state.isConnected {
                                Text("Default").font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
                            }
                            Menu {
                                Button("Use as default") { onSelectAccount(account) }
                                    .disabled(selectedAccountID == account.connectedAccountID && state.isConnected)
                                Button("Label Work") { onLabelAccount(account, "Work") }
                                    .disabled(accounts.contains { $0.connectedAccountID != account.connectedAccountID && accountLabels[$0.connectedAccountID] == "Work" })
                                Button("Label Personal") { onLabelAccount(account, "Personal") }
                                    .disabled(accounts.contains { $0.connectedAccountID != account.connectedAccountID && accountLabels[$0.connectedAccountID] == "Personal" })
                                Button("Clear label") { onLabelAccount(account, nil) }
                                    .disabled(accountLabels[account.connectedAccountID] == nil)
                                Divider()
                                Button("Disconnect this account", role: .destructive) { onDisconnectAccount(account) }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                            .disabled(state == .connecting)
                            .accessibilityLabel("Manage \(accountLabels[account.connectedAccountID] ?? account.displayName)")
                        }
                        .padding(10)
                    }
                    Button("Add another account", action: onReconnect)
                        .buttonStyle(ToolkitCardButtonStyle(prominence: .secondary))
                        .disabled(state == .connecting)
                }
            } else if state.isConnected {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "person.crop.circle").font(.system(size: 24)).foregroundStyle(DS.Colors.textSecondary)
                        if !toolkit.requiresNoAuthentication && !accounts.isEmpty {
                            Menu {
                                ForEach(accounts, id: \.connectedAccountID) { account in
                                    Button(account.displayName) { onSelectAccount(account) }
                                }
                            } label: {
                                Text(accounts.first { $0.connectedAccountID == selectedAccountID }?.displayName ?? "Connected account")
                                    .font(DS.Fonts.headline)
                            }
                            .menuStyle(.borderlessButton)
                            .help("Choose the account HeyMate uses")
                        } else {
                            Text("Connected to HeyMate").font(DS.Fonts.headline)
                        }
                        Spacer(minLength: 4)
                        Button("Disconnect", action: onDisconnect)
                            .buttonStyle(ToolkitCardButtonStyle(prominence: .secondary))
                    }
                    .padding(12)
                    if !toolkit.requiresNoAuthentication {
                        Divider().overlay(DS.Colors.borderSubtle)
                        Button(action: onReconnect) {
                            Label("Add another account", systemImage: "plus.circle.dashed")
                                .font(DS.Fonts.control).foregroundStyle(DS.Colors.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        }
                        .buttonStyle(.plain).pointerCursor()
                    }
                }
                .background(DS.Colors.surface2, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(DS.Colors.borderStrong.opacity(0.6), lineWidth: 1))
                .padding(.leading, 51)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHovered ? Color.white.opacity(0.025) : Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle().fill(DS.Colors.borderSubtle).frame(height: 1).padding(.leading, 67)
        }
        .animation(accessibilityReduceMotion ? nil : DS.Animation.controlSpring, value: isHovered)
        .onHover { isHovered = $0 }
    }

}

private struct ToolkitCardButtonStyle: ButtonStyle {
    enum Prominence {
        case primary
        case secondary
    }

    let prominence: Prominence
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DS.Fonts.sectionLabel)
            .foregroundStyle(foregroundColor)
            .frame(minWidth: 72)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if prominence == .primary {
                    // Connect sits on every row, so it stays neutral; the
                    // accent glass is kept for a page's one main action.
                    Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.16 : isHovered ? 0.13 : 0.09))
                } else {
                    Capsule().fill(backgroundColor(isPressed: configuration.isPressed))
                }
            }
            .overlay(Capsule().stroke(borderColor, lineWidth: 1))
            .scaleEffect(configuration.isPressed && !accessibilityReduceMotion ? 0.97 : 1)
            .animation(accessibilityReduceMotion ? nil : .easeOut(duration: DS.Animation.fast), value: configuration.isPressed)
            .animation(accessibilityReduceMotion ? nil : .easeOut(duration: DS.Animation.fast), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
                if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
    }

    private var foregroundColor: Color {
        prominence == .primary ? DS.Colors.textPrimary : DS.Colors.textSecondary
    }

    private var borderColor: Color {
        prominence == .primary ? Color.white.opacity(0.12) : DS.Colors.borderStrong
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        switch prominence {
        case .primary:
            if isPressed { return DS.Colors.accentHover }
            return isHovered ? DS.Colors.accentHover : DS.Colors.accent
        case .secondary:
            if isPressed { return DS.Colors.surface4 }
            return isHovered ? DS.Colors.surface3 : DS.Colors.surface2
        }
    }
}

private extension ComposioConnectionState {
    var needsAttention: Bool {
        if case .needsAttention = self { return true }
        return false
    }
}

private struct CustomIntegrationChoiceCard: View {
    let symbolName: String
    let title: String
    let detail: String
    let actionTitle: String
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbolName)
                    .font(DS.Fonts.title)
                    .foregroundColor(isEnabled ? DS.Colors.accentText : DS.Colors.textSecondary)
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                            .fill(isEnabled ? DS.Colors.accentSubtle : DS.Colors.surface3)
                    )

                Text(title)
                    .font(DS.Fonts.titleCompact)
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if !isEnabled {
                    Text("Schema required")
                        .font(DS.Fonts.micro)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundColor(DS.Colors.warningText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(DS.Colors.warning.opacity(0.10), in: Capsule())
                }
            }

            Text(detail)
                .font(DS.Fonts.caption)
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if isEnabled {
                Button(actionTitle, action: action)
                    .buttonStyle(DSPrimaryButtonStyle())
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(DSSecondaryButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .fill(DS.Colors.surface1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.extraLarge, style: .continuous)
                .stroke(DS.Colors.borderSubtle, lineWidth: 1)
        )
        .onHover { isHovered = $0 }
    }
}


// MARK: - Tiles and detail panel

let integrationDetailWidth: CGFloat = 400

enum IntegrationDetail: Hashable {
    case native(String)
    case web(String)
    case google
    case custom
    case composioKey
}

struct IntegrationStatus: Equatable {
    let text: String
    let color: Color

    static func of(_ state: ConnectorConnectionState) -> IntegrationStatus? {
        switch state {
        case .connected: return .init(text: "Connected", color: DS.Colors.success)
        case .connecting: return .init(text: "Connecting", color: DS.Colors.textSecondary)
        case .needsAttention: return .init(text: "Needs attention", color: DS.Colors.warningText)
        case .notConnected: return nil
        }
    }

    static func of(_ state: ComposioConnectionState) -> IntegrationStatus? {
        if state.isConnected { return .init(text: "Connected", color: DS.Colors.success) }
        if state == .connecting { return .init(text: "Connecting", color: DS.Colors.textSecondary) }
        if state.needsAttention { return .init(text: "Needs attention", color: DS.Colors.warningText) }
        return nil
    }
}

private struct IntegrationSymbolIcon: View {
    let symbolName: String
    var size: CGFloat
    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(DS.Colors.textPrimary)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(LinearGradient(colors: [DS.Colors.surface3, DS.Colors.surface2], startPoint: .top, endPoint: .bottom))
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
            )
            .accessibilityHidden(true)
    }
}

private struct IntegrationPill: View {
    let status: IntegrationStatus
    var showsDot = true
    var body: some View {
        HStack(spacing: 5) {
            if showsDot { Circle().fill(status.color).frame(width: 6, height: 6) }
            Text(status.text).lineLimit(1)
        }
        .font(DS.Fonts.statusWord)
        .foregroundStyle(status.color)
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(Capsule().fill(status.color.opacity(0.13)))
    }
}

private struct IntegrationTile<Icon: View>: View {
    let name: String
    let summary: String
    let status: IntegrationStatus?
    let policy: String?
    let isSelected: Bool
    let onConnect: (() -> Void)?
    let open: () -> Void
    @ViewBuilder var icon: () -> Icon
    @State private var hovered = false

    init(name: String, summary: String, status: IntegrationStatus?, policy: String?, isSelected: Bool,
         onConnect: (() -> Void)?, open: @escaping () -> Void, @ViewBuilder icon: @escaping () -> Icon) {
        self.name = name; self.summary = summary; self.status = status; self.policy = policy
        self.isSelected = isSelected; self.onConnect = onConnect; self.open = open; self.icon = icon
    }

    @Environment(\.integrationTilesCompact) private var compact

    var body: some View {
        Button(action: open) {
            if compact { row } else { card }
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .overlay(alignment: compact ? .trailing : .bottomTrailing) {
            if let onConnect, !compact {
                Button("Connect", action: onConnect)
                    .buttonStyle(ToolkitCardButtonStyle(prominence: .primary))
                    .padding(12)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: compact ? 10 : 14, style: .continuous)
                .fill(isSelected && compact ? DS.Colors.surface2 : (hovered ? DS.Colors.surface2 : DS.Colors.surface1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 10 : 14, style: .continuous)
                .stroke(isSelected ? DS.Colors.success : (hovered ? Color.white.opacity(0.14) : DS.Colors.borderSubtle),
                        lineWidth: isSelected ? 1.5 : 1)
        )
        .offset(y: hovered && !compact ? -2 : 0)
        .animation(.easeOut(duration: 0.15), value: hovered)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel([name, status?.text].compactMap { $0 }.joined(separator: ", "))
    }

    private var row: some View {
        HStack(spacing: 10) {
            icon()
            Text(name).font(DS.Fonts.control).foregroundStyle(DS.Colors.textPrimary).lineLimit(1)
            Spacer(minLength: 4)
            if let status {
                Circle().fill(status.color).frame(width: 7, height: 7)
                    .help(status.text)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var card: some View {
            VStack(alignment: .leading, spacing: 12) {
                icon()
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(DS.Fonts.controlLarge).foregroundStyle(DS.Colors.textPrimary).lineLimit(1)
                    Text(summary).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if let status { IntegrationPill(status: status) }
                    if let policy {
                        IntegrationPill(status: .init(text: policy, color: DS.Colors.textSecondary), showsDot: false)
                    }
                    if status == nil, onConnect == nil {
                        Text("Open").font(DS.Fonts.statusWord).foregroundStyle(DS.Colors.textTertiary)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
            .contentShape(Rectangle())
    }
}

private struct IntegrationTilesCompactKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var integrationTilesCompact: Bool {
        get { self[IntegrationTilesCompactKey.self] }
        set { self[IntegrationTilesCompactKey.self] = newValue }
    }
}

private extension ConnectorApprovalPolicy {
    /// Short enough to sit beside "Connected" on a tile without truncating.
    var tileName: String {
        switch self {
        case .askAlways: return "Always asks"
        case .askForWrites: return "Asks to write"
        case .askForExternalEffects: return "Asks to send"
        }
    }
}

private struct IntegrationDetailPanel<Content: View>: View {
    let onClose: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            content()
                .padding(26)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: integrationDetailWidth)
        .frame(maxHeight: .infinity)
        .background(Color(white: 0.075))
        .overlay(alignment: .leading) { Rectangle().fill(DS.Colors.borderSubtle).frame(width: 1) }
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark").font(DS.Glyph.small)
            }
            .dsToolbarIconButtonStyle()
            .keyboardShortcut(.cancelAction)
            .help("Close")
            .accessibilityLabel("Close details")
            .padding(14)
        }
        .shadow(color: .black.opacity(0.35), radius: 24, x: -8)
    }
}

private struct IntegrationDetailHeader<Icon: View>: View {
    let name: String
    let status: IntegrationStatus?
    @ViewBuilder var icon: () -> Icon
    var body: some View {
        HStack(spacing: 14) {
            icon()
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(DS.Fonts.hero).foregroundStyle(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let status { IntegrationPill(status: status) }
            }
        }
        .padding(.trailing, 30)
    }
}

private struct IntegrationFloorNote: View {
    var body: some View {
        Label("Sending, deleting, money and passwords always ask you, whatever you pick.", systemImage: "lock.shield")
            .font(DS.Fonts.caption)
            .foregroundStyle(DS.Colors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct NativeIntegrationDetail: View {
    let connector: Connector
    let state: ConnectorConnectionState
    let record: ConnectorRecord
    let onConnect: () -> Void
    let onDisconnect: () -> Void
    let onChangePolicy: (ConnectorApprovalPolicy) -> Void
    let onAddKey: () -> Void
    let showsReplaceKey: Bool

    private var showsPolicy: Bool { connector.transport != .appleNative }
    @State private var copiedCommand = false

    /// Why it needs attention, from the live state first, then the record.
    private var problem: String? {
        if case .needsAttention(let reason) = state, !reason.isEmpty { return reason }
        if !state.isConnected, record.isEnabled, let message = record.lastErrorMessage, !message.isEmpty { return message }
        return nil
    }

    /// The install hint, shown as a command only when the problem is that
    /// the tool is missing.
    private var fixCommand: String? {
        guard let hint = connector.installHint, let problem,
              problem.contains("not on your PATH") else { return nil }
        return hint
    }

    private func problemCard(_ problem: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(fixCommand != nil
                     ? "\(connector.requiredExecutableName ?? "The tool") isn't installed on this Mac. Run this in Terminal, then check again."
                     : problem.replacingOccurrences(of: "`", with: ""))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(DS.Fonts.body)
            .foregroundStyle(DS.Colors.warningText)

            if let fixCommand {
                HStack(alignment: .top, spacing: 8) {
                    Text(fixCommand)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(DS.Colors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(copiedCommand ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(fixCommand, forType: .string)
                        copiedCommand = true
                    }
                    .buttonStyle(ToolkitCardButtonStyle(prominence: .secondary))
                }
                .padding(12)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Colors.warningText.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(DS.Colors.warningText.opacity(0.25), lineWidth: 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            IntegrationDetailHeader(name: connector.displayName, status: IntegrationStatus.of(state)) {
                IntegrationSymbolIcon(symbolName: connector.symbolName, size: 60)
            }
            Text(connector.summary).font(DS.Fonts.bodyLarge).foregroundStyle(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let problem { problemCard(problem) }

            if !connector.capabilities.isEmpty {
                block("WHAT YOUR MATES CAN DO") {
                    VStack(spacing: 8) {
                        ForEach(connector.capabilities, id: \.self) { capability in
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark").font(DS.Glyph.small).foregroundStyle(DS.Colors.success)
                                    .frame(width: 22, height: 22)
                                    .background(DS.Colors.surface2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                Text(capability).font(DS.Fonts.body).foregroundStyle(DS.Colors.textPrimary)
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .background(DS.Colors.surface1, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }

            if showsPolicy && state.isConnected {
                block("BEFORE IT CHANGES SOMETHING") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 4) {
                            ForEach(ConnectorApprovalPolicy.allCases, id: \.self) { policy in
                                policyButton(policy)
                            }
                        }
                        .padding(4)
                        .background(DS.Colors.surface1, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Text(Self.explanation(record.approvalPolicy))
                            .font(DS.Fonts.body).foregroundStyle(DS.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        IntegrationFloorNote()
                    }
                }
            }

            block("DETAILS") {
                VStack(spacing: 0) {
                    detailRow("Runs", connector.transport.displayName)
                    detailRow("Riskiest action", connector.maximumRisk.displayName)
                }
            }

            HStack(spacing: 8) {
                if state.isConnected {
                    if showsReplaceKey {
                        Button("Replace key", action: onAddKey).buttonStyle(ToolkitCardButtonStyle(prominence: .secondary))
                    }
                    Spacer(minLength: 0)
                    Button("Disconnect", action: onDisconnect).buttonStyle(ToolkitCardButtonStyle(prominence: .secondary))
                } else if state == .connecting {
                    ProgressView().controlSize(.small)
                } else {
                    if connector.transport == .apiKey {
                        Button(ConnectorSecretStore.hasSecret(forConnectorID: connector.id) ? "Change key" : "Add key", action: onAddKey)
                            .buttonStyle(ToolkitCardButtonStyle(prominence: .secondary))
                    }
                    if problem != nil, record.isEnabled {
                        Button("Turn off", action: onDisconnect).buttonStyle(ToolkitCardButtonStyle(prominence: .secondary))
                    }
                    Spacer(minLength: 0)
                    Button(state == .notConnected ? "Connect" : "Check again", action: onConnect)
                        .buttonStyle(ToolkitCardButtonStyle(prominence: .primary))
                }
            }
        }
    }

    static func explanation(_ policy: ConnectorApprovalPolicy) -> String {
        switch policy {
        case .askAlways: return "Your mates ask before every use, even reading."
        case .askForWrites: return "Reading is free. Anything that writes or changes something asks you first."
        case .askForExternalEffects: return "Reads and changes you can undo run without asking."
        }
    }

    private func policyButton(_ policy: ConnectorApprovalPolicy) -> some View {
        let isOn = record.approvalPolicy == policy
        return Button { onChangePolicy(policy) } label: {
            Text(policy.displayName)
                .font(DS.Fonts.control)
                .multilineTextAlignment(.center)
                .foregroundStyle(isOn ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 40)
                .padding(.horizontal, 4)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isOn ? DS.Colors.surface3 : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func block<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(DS.Fonts.sectionLabel).tracking(0.8).foregroundStyle(DS.Colors.textTertiary)
            content()
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(DS.Colors.textSecondary)
            Spacer()
            Text(value).foregroundStyle(DS.Colors.textPrimary)
        }
        .font(DS.Fonts.body)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(DS.Colors.borderSubtle).frame(height: 1) }
    }
}

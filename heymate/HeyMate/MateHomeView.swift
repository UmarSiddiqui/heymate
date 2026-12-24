//
//  MateHomeView.swift
//  HeyMate
//
//  The chat application. Desktop fills the window with a mate rail and a
//  conversation. The notch uses the same view in a compact layout.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MateHomeView: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var mateInbox = MateInboxStore.shared
    @ObservedObject private var browserRuns = ChatBrowserRuns.shared
    @State private var inboxApprovalMateID: UUID?
    var isCompactLayout: Bool
    var onOpenSection: (DesktopSection) -> Void
    var onClose: (() -> Void)? = nil
    var onDetach: (() -> Void)? = nil
    var onAttach: (() -> Void)? = nil
    var shouldFocusComposerOnAppear: Bool = false
    var startsWithDrawerOpen: Bool = false

    @State private var searchText = ""
    @State private var isShowingSuggestions = false
    @State private var hoveredRailMateID: UUID?
    @State private var hoveredRailChatID: UUID?
    @State private var showsTaskUpdates = false
    @State private var taskUpdatesOwner = UUID()
    @FocusState private var isTaskUpdatesButtonFocused: Bool
    @State private var focusedAttention: MateDigestItem?
    @State private var revealsEarlierTasks = false
    @State private var expandedMessageIDs: Set<UUID> = []
    @State private var chatPendingDelete: ChatSession?
    @AppStorage(MateDigestDismissals.storageKey) private var dismissedDigestRaw = ""
    @State private var hoveredDigestID: String?
    @AppStorage(MateRailTab.storageKey) private var railTabRawValue = MateRailTab.defaultTab.rawValue
    @State private var isDrawerOpen = false
    /// Jobs whose plan is open in the chat's job strip.
    @State private var expandedPlanRunIDs: Set<UUID> = []
    @State private var isShowingNewMate = false
    @State private var isShowingSchedules = false
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    /// The ready-made agent the builder opens on, when a suggestion started it.
    @State private var builderRecipe: AgentRecipe?
    @State private var typedMessageInput = ""
    @State private var imageAttachments: [ChatImageAttachment] = []
    @State private var documentAttachments: [MateChatDocument] = []
    @State private var filesSheetMate: Mate?
    @State private var isShowingImageImporter = false
    @State private var attachmentErrorText: String?
    @State private var isConfirmingMateAgentRecoveryReset = false
    @State private var isImageDropTargeted = false
    /// The rail agent a file drag is hovering over.
    @State private var fileDropMateID: UUID?
    /// Catches ⌘V while the chat box has focus, for clipboards that hold
    /// an image and no text. See `ChatImagePaste`.
    @State private var imagePasteMonitor: Any?
    @State private var isNearBottom = true
    @State private var viewportHeight: CGFloat = 0
    @State private var transcriptContentMaxY: CGFloat = 0
    @State private var isHoveringTalk = false
    @State private var extraRevealed = 0
    @State private var previewedFilePath: String?
    @State private var isHoldingTalk = false
    @State private var settingsMate: Mate?
    /// The section agent settings opens on (deep links land on one section).
    @State private var settingsSection: MateSettingsSection = .profile
    @ObservedObject private var settingsRouter = MateSettingsRouter.shared
    @State private var appearanceMate: Mate?
    @State private var isShowingChatHistory = false
    @State private var matePendingDelete: Mate?
    @State private var matePendingArchive: Mate?
    @State private var filePendingDelete: String?
    @State private var isConfirmingFolderRemoval = false
    @State private var filesActionError: String?
    @FocusState private var isComposerFocused: Bool
    @FocusState private var focusedRailTab: MateRailTab?

    @State private var availableWidth: CGFloat = 1160

    private var usesCompactLayout: Bool {
        let sideWidth: CGFloat = columns.contains(.rail) ? MateHomeLayout.railWidth + 1
            : (columns.contains(.drawer) ? detailColumnWidth + 1 : 0)
        return isCompactLayout || availableWidth - sideWidth < MateHomeLayout.comfortableConversationWidth
    }

    private var detailColumnWidth: CGFloat {
        previewedFilePath == nil ? MateHomeLayout.drawerWidth
            : min(440, max(300, availableWidth - MateHomeLayout.minimumConversationWidth - 1))
    }

    private var columns: [MateHomeColumn] {
        MateHomeLayout.visibleColumns(
            isCompact: isCompactLayout, isDrawerOpen: isDrawerOpen || previewedFilePath != nil,
            availableWidth: availableWidth, detailWidth: previewedFilePath == nil ? MateHomeLayout.drawerWidth : 300
        )
    }

    private var presentsDetailsAsSheet: Bool { !columns.contains(.drawer) }

    private var activeMate: Mate? {
        let activeID = companionManager.activeMateID ?? companionManager.mateDirectory.defaultMateID
        return companionManager.mates.first { $0.id == activeID }
    }

    var body: some View {
        GeometryReader { geometry in
            chatColumns
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        }
        .background(WorkspaceBackground())
        .preferredColorScheme(.dark)
        .tint(DS.Colors.accent)
        .onReceive(companionManager.connectorToolCoordinator.$pendingRequest) {
            inboxApprovalMateID = $0?.owner?.mateID
        }
        .onReceive(settingsRouter.$pending) { request in
            guard request != nil, let request = settingsRouter.take(),
                  let mate = companionManager.mates.first(where: { $0.id == request.mateID }) else { return }
            settingsSection = request.section
            settingsMate = mate
        }
        .onReceive(settingsRouter.$filesMateID) { id in
            guard id != nil, let id = settingsRouter.takeFiles(),
                  let mate = companionManager.mates.first(where: { $0.id == id }), mate.folderPath != nil else { return }
            // Let the settings sheet finish closing before the Files sheet opens.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                filesSheetMate = mate
            }
        }
        .sheet(isPresented: Binding(
            get: { presentsDetailsAsSheet && !isDrawerOpen && previewedFilePath != nil },
            set: { if !$0 { previewedFilePath = nil } }
        )) {
            if let previewedFilePath {
                MateDocumentPreview(path: previewedFilePath, onClose: { self.previewedFilePath = nil })
                    .frame(minWidth: 380, minHeight: 480)
            }
        }
        .disclosureSound(isShowingNewMate, .sheet)
        .disclosureSound(settingsMate != nil, .sheet)
        .disclosureSound(isShowingChatHistory, .sheet)
        .sheet(isPresented: $isShowingNewMate, onDismiss: { builderRecipe = nil }) {
            AgentBuilderSheet(companionManager: companionManager, initialRecipe: builderRecipe)
        }
        .sheet(item: $filesSheetMate) { mate in
            if let folderPath = mate.folderPath {
                MateFilesView(folderPath: folderPath, mateName: mate.name, onAsk: { relativePath in
                    askAboutFile(relativePath, in: folderPath, mateID: mate.id)
                }, onClose: { filesSheetMate = nil })
            }
        }
        .sheet(isPresented: $isShowingSchedules) {
            MateSchedulesSheet(companionManager: companionManager)
        }
        .sheet(item: $settingsMate) { mate in
            MateSettingsSheet(
                mate: mate,
                companionManager: companionManager,
                initialSection: settingsSection,
                onOpenSection: onOpenSection,
                onSave: { name, job, soul, face in
                    companionManager.updateMateProfile(
                        id: mate.id,
                        name: name,
                        job: job,
                        soul: soul,
                        faceAssetName: face
                    )
                },
                onDelete: {
                    companionManager.deleteMate(id: mate.id)
                }
            )
        }
        .sheet(item: $appearanceMate) { mate in
            MiloCharacterEditor(mate: mate, initialToken: MateFace.selectionToken(for: mate)) { token in
                let current = companionManager.mates.first { $0.id == mate.id } ?? mate
                return companionManager.updateMateProfile(
                    id: mate.id, name: current.name, job: current.job,
                    soul: current.soul, faceAssetName: token
                )
            }
        }
        .sheet(isPresented: $isShowingChatHistory) {
            ChatHistoryPanel(companionManager: companionManager, onClose: {
                isShowingChatHistory = false
            })
        }
        .sheet(isPresented: compactDrawerPresented) {
            Group {
                if let previewedFilePath {
                    MateDocumentPreview(path: previewedFilePath, onClose: { self.previewedFilePath = nil })
                } else {
                    mateDrawer
                }
            }
                .frame(minWidth: 320, minHeight: 420)
                .confirmationDialog(
                    "Delete \(matePendingDelete?.name ?? "this agent")?",
                    isPresented: sheetDeleteDialogPresented,
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) { confirmDeleteMate() }
                    Button("Cancel", role: .cancel) { matePendingDelete = nil }
                } message: {
                    Text(pendingDeletionWarning)
                }
        }
        .fileImporter(
            isPresented: $isShowingImageImporter,
            allowedContentTypes: [.image, .pdf, .text, .sourceCode, .rtf, .commaSeparatedText, .data],
            allowsMultipleSelection: true,
            onCompletion: handleImageImport
        )
        .onAppear {
            installImagePasteMonitor()
            companionManager.recoverMateAgentChatIfNeeded(chatID: companionManager.currentChat.id)
            if startsWithDrawerOpen { isDrawerOpen = true }
            typedMessageInput = companionManager.currentChat.draftText ?? ""
            guard shouldFocusComposerOnAppear else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                isComposerFocused = true
            }
        }
        .onDisappear {
            companionManager.unregisterTaskUpdates(owner: taskUpdatesOwner)
            removeImagePasteMonitor()
        }
        .onChange(of: companionManager.currentChat.id) { _, _ in
            companionManager.recoverMateAgentChatIfNeeded(chatID: companionManager.currentChat.id)
            previewedFilePath = nil
            typedMessageInput = companionManager.currentChat.draftText ?? ""
            isNearBottom = true
        }
        // Each double-tap lands the cursor in the field, even when the notch
        // view was already on screen and onAppear does not fire again.
        .onChange(of: companionManager.typedComposerSummonCount) { _, _ in
            guard isTypeSummonedSurface else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                isComposerFocused = true
            }
        }
        .onChange(of: typedMessageInput) { _, newValue in
            companionManager.updateCurrentDraft(newValue)
        }
        .onChange(of: companionManager.currentChat.draftText) { _, draft in
            if let draft { typedMessageInput = draft }
        }
        .onChange(of: companionManager.requestedMateAttention, initial: true) { _, item in
            guard let item else { return }
            companionManager.requestedMateAttention = nil
            if item.kind == .routineStopped, item.targetID == nil,
               let mate = companionManager.mates.first(where: { $0.id == item.mateID }) {
                settingsSection = .proactive
                settingsMate = mate
            } else {
                focusedAttention = item
                showsTaskUpdates = true
            }
        }
        .onChange(of: showsTaskUpdates) { _, isOpen in
            if isOpen {
                companionManager.taskUpdatesEscape = (taskUpdatesOwner, dismissTaskUpdatesForEscape)
            } else {
                companionManager.unregisterTaskUpdates(owner: taskUpdatesOwner)
                focusedAttention = nil
            }
        }
        #if canImport(ImagePlayground)
        .modifier(ImagePlaygroundGate(concept: $companionManager.imagePlaygroundConcept) { url in
            companionManager.adoptImagePlaygroundFile(at: url)
        })
        #endif
        .confirmationDialog(
            "Delete \(matePendingDelete?.name ?? "this agent")?",
            isPresented: rootDeleteDialogPresented,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { confirmDeleteMate() }
            Button("Cancel", role: .cancel) { matePendingDelete = nil }
        } message: {
            Text(pendingDeletionWarning)
        }
        .confirmationDialog(
            "Delete this chat?",
            isPresented: Binding(
                get: { chatPendingDelete != nil },
                set: { if !$0 { chatPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let session = chatPendingDelete {
                    companionManager.deleteChat(id: session.id)
                }
                chatPendingDelete = nil
            }
            Button("Cancel", role: .cancel) { chatPendingDelete = nil }
        } message: {
            Text("\(chatPendingDelete?.title ?? "This chat") is removed from your history.")
        }
        .confirmationDialog(
            "Archive \(matePendingArchive?.name ?? "this agent")?",
            isPresented: archiveDialogPresented,
            titleVisibility: .visible
        ) {
            Button("Archive") {
                if let mate = matePendingArchive {
                    companionManager.archiveMate(id: mate.id)
                }
                matePendingArchive = nil
            }
            Button("Cancel", role: .cancel) { matePendingArchive = nil }
        } message: {
            Text("They leave the main list. You can unarchive them from Archived.")
        }
    }

    private var chatColumns: some View {
        HStack(spacing: 0) {
            if columns.contains(.rail) {
                mateRail
                    .frame(width: MateHomeLayout.railWidth)
                Rectangle().fill(DS.Colors.borderSubtle).frame(width: 1)
            }
            conversation
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The header sits in the titlebar row, level with the
                // traffic lights, instead of under an empty band.
                .ignoresSafeArea(.container, edges: usesCompactLayout ? [] : .top)
            if columns.contains(.drawer), let previewedFilePath {
                Rectangle().fill(DS.Colors.borderSubtle).frame(width: 1)
                MateDocumentPreview(path: previewedFilePath, onClose: { self.previewedFilePath = nil })
                    .frame(width: detailColumnWidth)
            } else if columns.contains(.drawer) {
                Rectangle().fill(DS.Colors.borderSubtle).frame(width: 1)
                mateDrawer
                    .frame(width: MateHomeLayout.drawerWidth)
            }
        }
    }

    private var compactDrawerPresented: Binding<Bool> {
        Binding(
            get: { presentsDetailsAsSheet && isDrawerOpen },
            set: { isDrawerOpen = $0 }
        )
    }

    // MARK: Rail

    /// With Mates off there is one agent, so only HeyMate's chats show.
    private var railTab: MateRailTab {
        companionManager.matesEnabled ? MateRailTab.stored(railTabRawValue) : .chats
    }

    private var mateRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                BrandAppIcon(size: 26)
                    .accessibilityHidden(true)
                Text("HeyMate")
                    .font(DS.Fonts.title)
                Spacer(minLength: 0)
            }
            .foregroundStyle(DS.Colors.textPrimary)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 18)

            if companionManager.matesEnabled {
                railTabBar
                    .padding(.horizontal, 12)
                    .onChange(of: railTabRawValue) { _, _ in
                        searchText = ""
                    }
            }


            // Search and "new mate" share one row, like a messages inbox.
            HStack(spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(DS.Glyph.small)
                        .foregroundColor(DS.Colors.textTertiary)
                    TextField(railTab.searchPrompt, text: $searchText)
                        .textFieldStyle(.plain)
                        .font(DS.Fonts.bodyLarge)
                        .accessibilityLabel(railTab.searchPrompt)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(DS.Colors.surface2.opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous))

                if railTab == .mates {
                    Button {
                        isShowingNewMate = true
                    } label: {
                        Image(systemName: "plus")
                            .font(DS.Glyph.regular)
                    }
                    .dsToolbarIconButtonStyle()
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .contextMenu {
                        Button("Import Agent from File…") {
                            MateFileTransfer.importFromFile(companionManager: companionManager)
                        }
                        Button("All Schedules…") { isShowingSchedules = true }
                    }
                    .help("New agent (⇧⌘N). Right-click to import or see all schedules")
                    .accessibilityLabel("New agent")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 10)

            switch railTab {
            case .chats:
                chatsRailList
            case .mates:
                matesRailList
            }

            Divider().overlay(DS.Colors.borderSubtle)
            // Labeled rows, not a lone gear: there are only two places to
            // go, and a 28pt unlabeled icon was easy to miss.
            VStack(spacing: 2) {
                if !companionManager.matesEnabled {
                    SettingsSidebarItem(title: "Show as days", symbolName: "calendar.day.timeline.left") {
                        UserDefaults.standard.set(false, forKey: CompanionManager.showsChatsAsListKey)
                    }
                }
                SettingsSidebarItem(title: "Waiting on You", symbolName: "bell",
                                    isSelected: showsTaskUpdates, badge: taskUpdateCount) {
                    showsTaskUpdates.toggle()
                }
                .accessibilityValue("\(taskUpdateCount) pending")
                .focused($isTaskUpdatesButtonFocused)
                .popover(isPresented: $showsTaskUpdates) { taskUpdatesPopover }
                ForEach(MateHomeLayout.workspaceSections) { section in
                    SettingsSidebarItem(
                        title: section.displayName,
                        symbolName: section.symbolName
                    ) {
                        onOpenSection(section)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
        .background(WorkspaceBackground())
    }

    /// Chats and Mates. Drawn with DS tokens rather than a system segmented
    /// control, which would pick up the system accent color.
    private var railTabBar: some View {
        HStack(spacing: 2) {
            ForEach(MateRailTab.allCases) { tab in
                let isSelected = tab == railTab
                Button {
                    railTabRawValue = tab.rawValue
                } label: {
                    Text(tab.title)
                        .font(DS.Fonts.control)
                        .foregroundColor(isSelected ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background {
                            if isSelected { DSSelectionSurface(cornerRadius: DS.CornerRadius.small - 2) }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.small - 2, style: .continuous)
                                .stroke(focusedRailTab == tab ? DS.Colors.focusRing : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                // A DS ring instead of the system one, which uses the accent color.
                .focusEffectDisabled()
                .focused($focusedRailTab, equals: tab)
                .accessibilityLabel("\(tab.title) tab")
                .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                .fill(DS.Colors.surface2.opacity(0.7))
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar: Chats or Mates")
    }

    // MARK: Chats tab

    private var mainChats: [ChatSession] {
        MainChatList.sessions(
            saved: companionManager.savedChats,
            current: companionManager.currentChat,
            defaultMateID: companionManager.mateDirectory.defaultMateID,
            query: searchText
        )
    }

    private var chatsRailList: some View {
        let chats = mainChats
        let selectedID = MainChatList.selectedID(
            current: companionManager.currentChat,
            activeMateID: companionManager.activeMateID,
            defaultMateID: companionManager.mateDirectory.defaultMateID
        )
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    railHeader(searchText.isEmpty ? "Chats" : "Results")
                    if chats.isEmpty {
                        Text(searchText.isEmpty ? "Chats with HeyMate show up here." : "No chats match that.")
                            .font(DS.Fonts.caption)
                            .foregroundColor(DS.Colors.textTertiary)
                            .padding(.horizontal, 12)
                            .padding(.top, 6)
                    }
                    ForEach(chats) { session in
                        chatRow(session, selected: session.id == selectedID)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }
        }
    }

    private func chatRow(_ session: ChatSession, selected: Bool) -> some View {
        let isSaved = companionManager.savedChats.contains { $0.id == session.id }
        let mate = companionManager.mates.first(where: { $0.id == (session.mateID ?? companionManager.mateDirectory.defaultMateID) })
        return HStack(spacing: 10) {
            Button {
                openMainChat(session)
            } label: {
                HStack(spacing: 10) {
                    if let mate {
                        railFace(mate, size: 38)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(session.title)
                                .font(DS.Fonts.headline)
                                .foregroundColor(selected ? DS.Colors.textPrimary : DS.Colors.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(MateRailPreview.timestamp(session.updatedAt))
                                .font(DS.Fonts.caption)
                                .foregroundColor(selected ? DS.Colors.textPrimary.opacity(0.7) : DS.Colors.textTertiary)
                                .lineLimit(1)
                        }
                        Text(session.previewText.isEmpty ? "Start a conversation" : session.previewText)
                            .font(DS.Fonts.body)
                            .foregroundColor(selected ? DS.Colors.textPrimary.opacity(0.78) : DS.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .accessibilityLabel("Open chat \(session.title)")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(MateSelectionSurface(selected: selected, hovered: hoveredRailChatID == session.id))
        .onHover { isHovering in
            if isHovering {
                hoveredRailChatID = session.id
            } else if hoveredRailChatID == session.id {
                hoveredRailChatID = nil
            }
        }
        .contextMenu {
            if isSaved {
                Button("Delete", role: .destructive) { chatPendingDelete = session }
            }
        }
    }

    /// Opens a main HeyMate chat, leaving any mate chat that is open.
    private func openMainChat(_ session: ChatSession) {
        let defaultID = companionManager.mateDirectory.defaultMateID
        let mateIsOpen = (companionManager.activeMateID ?? defaultID) != defaultID
        if session.id == companionManager.currentChat.id {
            // The fresh, unsaved chat is already open; just make sure main
            // HeyMate is the active mate.
            if mateIsOpen { companionManager.startNewMainChat() }
            return
        }
        if companionManager.savedChats.contains(where: { $0.id == session.id }) {
            companionManager.openChat(id: session.id)
        } else {
            companionManager.startNewMainChat()
        }
    }

    // MARK: Mates tab

    private var matesRailList: some View {
        VStack(alignment: .leading, spacing: 0) {

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    MateWakeOffers(companionManager: companionManager)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 4)
                    if !digest.items.isEmpty {
                        railHeader(digest.hiddenCount > 0 ? "Needs you · \(digest.hiddenCount) more below" : "Needs you")
                        ForEach(digest.items) { item in
                            digestRow(item)
                        }
                    }
                    if !rail.pinned.isEmpty {
                        railHeader("Pinned")
                        ForEach(rail.pinned) { mate in
                            mateRow(mate)
                                .transition(railRowTransition)
                        }
                    }
                    if !suggestedAgents.isEmpty {
                        DisclosureGroup("Add a specialist", isExpanded: $isShowingSuggestions) {
                            ForEach(suggestedAgents) { suggestion in
                                suggestedRow(suggestion)
                            }
                        }
                        .disclosureGroupStyle(.ds)
                        .font(DS.Fonts.control)
                        .foregroundStyle(DS.Colors.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 10)
                    }
                    if showsActiveMateHeader {
                        railHeader(searchText.isEmpty ? "Mates" : "Results")
                    }
                    if rail.others.isEmpty && rail.pinned.isEmpty && (archivedRail.isEmpty || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        Text(searchText.isEmpty ? "New mates show up here." : "No mates match that.")
                            .font(DS.Fonts.caption)
                            .foregroundColor(DS.Colors.textTertiary)
                            .padding(.horizontal, 12)
                            .padding(.top, 6)
                    }
                    ForEach(rail.others) { mate in
                        mateRow(mate)
                            .transition(railRowTransition)
                    }
                    if !archivedRail.isEmpty {
                        railHeader("Archived")
                        ForEach(archivedRail) { mate in
                            mateRow(mate)
                                .transition(railRowTransition)
                        }
                    }
                }
            .padding(.horizontal, 8)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .animation(
                .cueExit(.levelDown, reduceMotion: accessibilityReduceMotion),
                value: companionManager.mates.map(\.id)
            )
            }
        }
    }

    /// A deleted agent slides down and fades with the level-down sound.
    private var railRowTransition: AnyTransition {
        .asymmetric(insertion: .identity, removal: .cueExit(.levelDown, reduceMotion: accessibilityReduceMotion))
    }

    private var rail: (pinned: [Mate], others: [Mate]) {
        MateRailOrder.split(
            mates: companionManager.mates,
            sessions: companionManager.savedChats,
            query: searchText,
            defaultMateID: companionManager.mateDirectory.defaultMateID
        )
    }

    /// What is blocked on the person across every agent. Hidden while
    /// searching. Unread replies are left to the dot on each agent's row:
    /// repeating them here pushed the agents themselves out of a short rail.
    private var digest: (items: [MateDigestItem], hiddenCount: Int) {
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return ([], 0) }
        return MateDigest.make(
            mates: companionManager.mates,
            routines: companionManager.routines,
            runs: companionManager.agentRuns,
            owners: companionManager.mateRunOwners,
            sessions: companionManager.savedChats,
            defaultMateID: companionManager.mateDirectory.defaultMateID,
            activeMateID: companionManager.activeMateID,
            includesUnread: false,
            proposals: mateInbox.pendingItems.filter { $0.proposal != nil },
            dismissed: MateDigestDismissals.decode(dismissedDigestRaw)
        )
    }

    private func dismissDigest(_ item: MateDigestItem) {
        withAnimation(.easeOut(duration: 0.18)) {
            dismissedDigestRaw = MateDigestDismissals.dismissing(item, in: dismissedDigestRaw, current: digest.items)
        }
    }

    private func digestColor(_ kind: MateDigestItem.Kind) -> Color {
        switch kind {
        case .needsOK: return DS.Colors.warning
        case .routineStopped: return DS.Colors.destructive
        case .proposal: return DS.Colors.textPrimary
        case .unread: return DS.Colors.info
        }
    }

    private func digestRow(_ item: MateDigestItem) -> some View {
        HStack(spacing: 0) {
            digestOpenButton(item)
            if hoveredDigestID == item.id {
                Button {
                    dismissDigest(item)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(DS.Colors.textTertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Dismiss until something changes")
                .accessibilityLabel("Dismiss \(item.mateName)")
                .padding(.trailing, 4)
            }
        }
        .onHover { hoveredDigestID = $0 ? item.id : (hoveredDigestID == item.id ? nil : hoveredDigestID) }
        .accessibilityAction(named: "Dismiss") { dismissDigest(item) }
    }

    private func digestOpenButton(_ item: MateDigestItem) -> some View {
        Button {
            companionManager.openMate(id: item.mateID)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(digestColor(item.kind))
                    .frame(width: 7, height: 7)
                    .frame(width: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    // The name and a short badge: a full sentence does not
                    // fit the rail next to a long agent name.
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.mateName)
                            .font(DS.Fonts.headline)
                            .foregroundColor(DS.Colors.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(item.badge)
                            .font(DS.Fonts.caption.weight(.semibold))
                            .foregroundColor(digestColor(item.kind))
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                    Text(item.detail)
                        .font(DS.Fonts.body)
                        .foregroundColor(DS.Colors.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(item.detail)
        .accessibilityLabel("\(item.title). \(item.detail)")
        .accessibilityHint("Opens \(item.mateName)")
    }

    private var suggestedAgents: [AgentRecipe] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty else { return [] }
        return companionManager.agentOffers
    }

    private func suggestedRow(_ suggestion: AgentRecipe) -> some View {
        Button {
            builderRecipe = suggestion
            isShowingNewMate = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: suggestion.symbolName)
                    .font(DS.Glyph.regular)
                    .foregroundColor(DS.Colors.textTertiary)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(suggestion.name)
                        .font(DS.Fonts.headline)
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                    Text(suggestion.outcome)
                        .font(DS.Fonts.body)
                        .foregroundColor(DS.Colors.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(suggestion.outcome)
        .accessibilityLabel("Add \(suggestion.name). \(suggestion.outcome)")
    }

    private func liveFace(_ mate: Mate, size: CGFloat) -> some View {
        LiveMateFaceView(mate: mate, size: size, manager: companionManager)
            .cueMotion(.question, anchor: .bottom)
            .overlay(alignment: .topTrailing) {
                CueProp(kind: .questionMark)
                    .offset(x: 6, y: -8)
            }
    }


    private var archivedRail: [Mate] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty else { return [] }
        return companionManager.mates
            .filter(\.archived)
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var showsActiveMateHeader: Bool {
        if !rail.pinned.isEmpty || !rail.others.isEmpty { return true }
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !archivedRail.isEmpty && !searching { return false }
        return true
    }

    private func railHeader(_ title: String) -> some View {
        Text(title)
            .font(DS.Fonts.sectionLabel)
            .foregroundColor(DS.Colors.textTertiary)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    private func mateRow(_ mate: Mate) -> some View {
        let selected = mate.id == (companionManager.activeMateID ?? companionManager.mateDirectory.defaultMateID)
        let presence = MateHomeLayout.presence(
            for: mate.id,
            routines: companionManager.routines,
            isWorking: isMateWorking(mate)
        )
        let preview = MateRailPreview.make(
            for: mate,
            sessions: companionManager.savedChats,
            defaultMateID: companionManager.mateDirectory.defaultMateID
        )
        return HStack(alignment: .center, spacing: 4) {
            Button {
                openMateFromRow(mate)
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    railFace(mate, size: 38)
                        .overlay {
                            if let ring = railRing(mate, presence: presence) {
                                Circle().strokeBorder(ring, lineWidth: 2).padding(-4)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(2)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(mate.name)
                                .font(DS.Fonts.headline)
                                .foregroundColor((selected ? DS.Colors.textPrimary : DS.Colors.textPrimary))
                                .lineLimit(1)
                                .layoutPriority(1)
                            Spacer(minLength: 4)
                            // On hover the row tools need this space; the ring
                            // around the face still shows the status.
                            if hoveredRailMateID == mate.id {
                                EmptyView()
                            } else if presence != .idle {
                                Text(presence.label)
                                    .font(DS.Fonts.caption.weight(.medium))
                                    .foregroundColor(presence == .working ? DS.Colors.warningText : (selected ? DS.Colors.textPrimary.opacity(0.68) : DS.Colors.textTertiary))
                                    .lineLimit(1)
                                    .fixedSize()
                            } else if let date = preview.date {
                                Text(MateRailPreview.timestamp(date))
                                    .font(DS.Fonts.caption)
                                    .foregroundColor((selected ? DS.Colors.textPrimary.opacity(0.68) : DS.Colors.textTertiary))
                                    .lineLimit(1)
                            }
                        }
                        Text(preview.text)
                            .font(DS.Fonts.body)
                            .foregroundColor(mate.unreadCount > 0 ? (selected ? DS.Colors.textPrimary : DS.Colors.textPrimary) : (selected ? DS.Colors.textPrimary.opacity(0.78) : DS.Colors.textSecondary))
                            .lineLimit(1)
                            // Ends before the hover tools that float over this line.
                            .padding(.trailing, hoveredRailMateID == mate.id ? Self.railToolsWidth : 0)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .accessibilityLabel("Open \(mate.name)")
            if mate.archived {
                Button("Unarchive") {
                    companionManager.unarchiveMate(id: mate.id)
                }
                .dsCapsuleButtonStyle(.quiet, height: DS.ControlSize.small)
            }
            if mate.unreadCount > 0 {
                Circle()
                    .fill(companionManager.themeColor)
                    .frame(width: 8, height: 8)
                    .accessibilityLabel("Unread")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MateSelectionSurface(
            selected: selected,
            hovered: hoveredRailMateID == mate.id || fileDropMateID == mate.id
        ))
        // Row tools appear on hover only and float over the end of the
        // preview line, so the name keeps the rail's full width.
        .overlay(alignment: .bottomTrailing) {
            if hoveredRailMateID == mate.id {
                HStack(spacing: 2) {
                    mateRailControl("Edit", systemImage: "pencil", onGlass: false) {
                        beginMateSettings(mate)
                    }
                    mateRailControl(
                        mate.pinned ? "Unpin" : "Pin",
                        systemImage: mate.pinned ? "pin.fill" : "pin",
                        onGlass: false
                    ) {
                        companionManager.toggleMatePinned(id: mate.id)
                    }
                    mateRailControl(
                        mate.unreadCount > 0 ? "Mark as Read" : "Mark as Unread",
                        systemImage: mate.unreadCount > 0 ? "envelope.open" : "envelope",
                        onGlass: false
                    ) {
                        if mate.unreadCount > 0 {
                            companionManager.markMateRead(id: mate.id)
                        } else {
                            companionManager.markMateUnread(id: mate.id)
                        }
                    }
                }
                .padding(.trailing, 8)
                .padding(.bottom, 6)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !mate.archived else { return false }
            handDroppedFiles(urls, to: mate.id)
            return true
        } isTargeted: { targeted in
            if targeted, !mate.archived {
                fileDropMateID = mate.id
            } else if fileDropMateID == mate.id {
                fileDropMateID = nil
            }
        }
        // Hairline between rows, starting after the face, as in an inbox.
        .overlay(alignment: .bottom) {
            if !selected {
                Rectangle()
                    .fill(DS.Colors.borderSubtle)
                    .frame(height: 1)
                    .padding(.leading, 54)
                    .padding(.trailing, 8)
                    .offset(y: 1)
            }
        }
        .onHover { isHovering in
            if isHovering {
                hoveredRailMateID = mate.id
            } else if hoveredRailMateID == mate.id {
                hoveredRailMateID = nil
            }
        }
        .contextMenu {
            Button("Edit…") { beginMateSettings(mate) }
            Button(mate.pinned ? "Unpin" : "Pin") {
                companionManager.toggleMatePinned(id: mate.id)
            }
            if mate.archived {
                Button("Unarchive") { companionManager.unarchiveMate(id: mate.id) }
            } else if !mate.conductsOthers {
                Button("Archive") { matePendingArchive = mate }
            }
            Button("Mark as Unread") { companionManager.markMateUnread(id: mate.id) }
            Button("Mark as Read") { companionManager.markMateRead(id: mate.id) }
            Divider()
            if !mate.conductsOthers {
                Button("Duplicate") { companionManager.duplicateMate(id: mate.id) }
            }
            Button("Export as File…") { MateFileTransfer.export(mateID: mate.id, companionManager: companionManager) }
            if !mate.conductsOthers {
                Divider()
                Button("Delete", role: .destructive) { matePendingDelete = mate }
            }
        }
    }

    /// Three small tool buttons and their spacing, plus a little air.
    private static let railToolsWidth: CGFloat = DS.ControlSize.small * 3 + 2 * 2 + 10

    private func mateRailControl(
        _ title: String,
        systemImage: String,
        onGlass: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(DS.Glyph.small)
        }
        .dsToolbarIconButtonStyle(size: DS.ControlSize.small, onGlass: onGlass)
        .help(title)
        .accessibilityLabel(title)
    }

    private func openMateFromRow(_ mate: Mate) {
        if NSEvent.modifierFlags.contains(.shift) {
            companionManager.toggleMatePinned(id: mate.id)
        } else {
            companionManager.openMate(id: mate.id)
        }
    }

    private func beginMateSettings(_ mate: Mate) {
        settingsSection = .profile
        settingsMate = mate
    }

    /// Rail faces are part of the row's open button; the character editor
    /// lives on the chat header face and the row's Edit tool.
    /// Amber when the mate is waiting on you, accent while it works.
    private func railRing(_ mate: Mate, presence: MatePresence) -> Color? {
        let needsYou = mateInbox.blockingItems.contains { $0.mateID == mate.id }
            || companionManager.agentRuns.contains { $0.status.needsUser && $0.chatOwner?.mateID == mate.id }
        if needsYou { return DS.Colors.warningText }
        return presence == .working ? DS.Colors.accent : nil
    }

    private func railFace(_ mate: Mate, size: CGFloat) -> some View {
        MateFaceView(mate: mate, size: size)
            .allowsHitTesting(false)
            .frame(width: size, height: size)
    }

    private func mateFaceEditorButton(_ mate: Mate, size: CGFloat) -> some View {
        Button { appearanceMate = mate } label: {
            MateFaceView(mate: mate, size: size)
                .allowsHitTesting(false)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .pointerCursor()
        .help("Edit character")
        .accessibilityLabel("Edit character for \(mate.name)")
    }

    private func editableMateIdentity(size: CGFloat, nameFont: Font, nameColor: Color) -> some View {
        HStack(spacing: 8) {
            if let mate = activeMate {
                mateFaceEditorButton(mate, size: size)
                Button {
                    beginMateSettings(mate)
                } label: {
                    Text(mate.name)
                        .font(nameFont)
                        .foregroundColor(nameColor)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Edit picture, details, and soul")
                .accessibilityLabel("Edit \(mate.name)")
            }
        }
    }

    private func isMateWorking(_ mate: Mate) -> Bool {
        // A mate's own unfinished job counts even while another mate is open.
        if companionManager.agentRuns.contains(where: {
            $0.chatOwner?.mateID == mate.id && ($0.status == .planning || $0.status == .running)
        }) { return true }
        guard companionManager.liveStateOwnerMateID == mate.id else { return false }
        if !companionManager.streamingAssistantText.isEmpty || companionManager.streamingAssistantReel != nil { return true }
        switch companionManager.state {
        case .thinking, .capturingContext, .speaking, .finalizingTranscript, .agentRunning:
            return true
        default:
            return false
        }
    }

    // MARK: Conversation

    private var conversation: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                conversationHeader
                    .cueMotion(.homeReveal, part: .item(0))
                    .overlay { CueSparkles(sound: .homeReveal) }
                transcript(proxy)
                    .cueMotion(.homeReveal, part: .item(1))
                if !isNearBottom && !companionManager.currentChat.messages.isEmpty {
                    latestButton(proxy)
                }
                mateJobsStrip
                if let mate = activeMate {
                    MateBrowserLivePanel(mateID: mate.id)
                        .frame(maxWidth: MateHomeLayout.readingMeasure)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, usesCompactLayout ? 12 : 20)
                        .padding(.top, 8)
                }
                composer
                    .frame(maxWidth: MateHomeLayout.readingMeasure)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
                    .padding(.horizontal, usesCompactLayout ? 12 : 20)
                    .padding(.bottom, usesCompactLayout ? 10 : 16)
                    .background(alignment: .bottom) {
                        // The floor eases darker so the bar has somewhere to rest.
                        LinearGradient(
                            stops: [
                                .init(color: DS.Colors.homeBackground.opacity(0), location: 0),
                                .init(color: DS.Colors.homeBackground, location: 0.7)
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(maxHeight: usesCompactLayout ? 90 : 110)
                        .allowsHitTesting(false)
                    }
                    .cueMotion(.homeReveal, part: .item(2))
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            // Pictures ride in the message; other files go to the agent's inbox.
            // PDFs, documents, text and code become chips on the message.
            let dropped = MateChatDocuments.classify(urls)
            if !dropped.images.isEmpty { addImageFiles(dropped.images) }
            if !dropped.documents.isEmpty { addDocumentFiles(dropped.documents) }
            if !dropped.other.isEmpty {
                handDroppedFiles(
                    dropped.other,
                    to: companionManager.activeMateID ?? companionManager.mateDirectory.defaultMateID
                )
            }
            return true
        } isTargeted: { isImageDropTargeted = $0 }
    }

    private var conversationHeader: some View {
        VStack(spacing: 6) {
            if usesCompactLayout { compactHeaderIdentity }
            HStack(alignment: .center, spacing: 10) {
                if let mate = activeMate {
                    MateBrowserToolbarButton(mateID: mate.id)
                    if mate.folderPath != nil {
                        Button { filesSheetMate = mate } label: {
                            Image(systemName: "folder").font(DS.Glyph.regular)
                        }
                        .dsToolbarIconButtonStyle()
                        .help("\(mate.name)'s files")
                        .accessibilityLabel("Open \(mate.name)'s files")
                    }
                }
                Spacer(minLength: 8)
                if !columns.contains(.rail) {
                    Button { showsTaskUpdates.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bell")
                            if taskUpdateCount > 0 { Text("\(taskUpdateCount)").font(DS.Fonts.micro).monospacedDigit() }
                        }.font(DS.Glyph.regular)
                    }
                    .dsToolbarIconButtonStyle(isActive: showsTaskUpdates)
                    .help("Waiting on You")
                    .accessibilityLabel("Waiting on You")
                    .accessibilityValue("\(taskUpdateCount) pending")
                    .focused($isTaskUpdatesButtonFocused)
                    .popover(isPresented: $showsTaskUpdates) { taskUpdatesPopover }
                }
                // On desktop, main HeyMate's chats live in the rail's Chats tab,
                // so history here is only for a mate's own past chats.
                if showsChatHistoryButton {
                    Button {
                        isShowingChatHistory = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(DS.Glyph.regular)
                    }
                    .dsToolbarIconButtonStyle()
                    .help(chatHistoryHelp)
                    .accessibilityLabel(chatHistoryHelp)
                }
                Button {
                    companionManager.startNewChat()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(DS.Glyph.regular)
                }
                .dsToolbarIconButtonStyle()
                .keyboardShortcut("n", modifiers: .command)
                .help("New chat with \(activeMate?.name ?? Mate.defaultName) (⌘N)")
                .accessibilityLabel("New chat with \(activeMate?.name ?? Mate.defaultName)")
                .contextMenu {
                    if !isMainHeyMateActive {
                        Button("New chat with HeyMate") { companionManager.startNewMainChat() }
                    }
                }
                // Wide layouts open the drawer from the name pill centered
                // above the chat; a second button did the same thing.
                if usesCompactLayout {
                    Button {
                        UISoundPlayer.shared.playDisclosure(.pane, isOpen: !isDrawerOpen)
                        isDrawerOpen.toggle()
                    } label: {
                        Image(systemName: "sidebar.right")
                            .font(DS.Glyph.regular)
                    }
                    .dsToolbarIconButtonStyle(isActive: isDrawerOpen)
                    .help(isDrawerOpen ? "Hide agent details" : "Agent details")
                    .accessibilityLabel(isDrawerOpen ? "Hide agent details" : "Agent details")
                }
                if usesCompactLayout {
                    Menu {
                        ForEach(MateHomeLayout.workspaceSections) { section in
                            Button(section.displayName) { onOpenSection(section) }
                        }
                    } label: {
                        Image(systemName: "gearshape")
                            .font(DS.Glyph.regular)
                            .frame(width: 28, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 32)
                }
                if let onAttach { AttachToNotchButton(action: onAttach) }
                if let onDetach {
                    Button(action: onDetach) {
                        Image(systemName: "macwindow.on.rectangle")
                            .font(DS.Glyph.regular)
                    }
                    .dsToolbarIconButtonStyle()
                    .help("Detach into a window")
                    .accessibilityLabel("Detach into a window")
                }
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "chevron.up")
                            .font(DS.Glyph.small)
                    }
                    .dsToolbarIconButtonStyle()
                    .help("Collapse to notch")
                    .accessibilityLabel("Collapse to notch")
                    .keyboardShortcut("w", modifiers: .command)
                }
            }
        }
        .foregroundColor(DS.Colors.textSecondary)
        .padding(.horizontal, usesCompactLayout ? 12 : 22)
        // In the desktop window the rail sits under the close, minimise and
        // zoom buttons. With the rail folded away (agent details open on a
        // narrow window) the header starts at the window edge, so step past them.
        .padding(.leading, headerClearsWindowButtons ? 66 : 0)
        .padding(.vertical, 10)
        .frame(minHeight: usesCompactLayout ? nil : (liveStatus == nil ? 64 : 80))
        .overlay {
            if !usesCompactLayout {
                centeredMateIdentity
            }
        }
    }

    /// True in the desktop window (no notch close button) when no rail sits
    /// under the window's traffic lights.
    private var headerClearsWindowButtons: Bool {
        onClose == nil && !columns.contains(.rail)
    }

    private var compactHeaderIdentity: some View {
        HStack(spacing: 8) {
            if usesCompactLayout {
                headerTitles
            }
            if usesCompactLayout, companionManager.matesEnabled {
                Menu {
                    ForEach(companionManager.mates.filter { !$0.archived }) { mate in
                        Button(mate.name) { companionManager.openMate(id: mate.id) }
                    }
                    Divider()
                    Button("New agent") { isShowingNewMate = true }
                    if let mate = activeMate {
                        Divider()
                        if mate.archived {
                            Button("Unarchive") { companionManager.unarchiveMate(id: mate.id) }
                        } else if !mate.conductsOthers {
                            Button("Archive") { matePendingArchive = mate }
                        }
                        if !mate.conductsOthers {
                            Button("Delete", role: .destructive) { matePendingDelete = mate }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(DS.Glyph.small)
                        .frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)
                .help("Switch agent")
            }
            Spacer(minLength: 0)
        }
    }

    private var isMainHeyMateActive: Bool {
        let defaultID = companionManager.mateDirectory.defaultMateID
        return (companionManager.activeMateID ?? defaultID) == defaultID
    }

    private var showsChatHistoryButton: Bool {
        usesCompactLayout || !isMainHeyMateActive
    }

    private var chatHistoryHelp: String {
        if !isMainHeyMateActive, let mate = activeMate {
            return "Past chats with \(mate.name)"
        }
        return "Chat history"
    }

    /// Name and character controls for the current mate.
    private var centeredMateIdentity: some View {
        VStack(spacing: 4) {
            if let mate = activeMate {
                Button {
                    appearanceMate = mate
                } label: {
                    liveFace(mate, size: hasBlobatarCompanion ? 40 : 30)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Edit character")
                .accessibilityLabel("Edit character for \(mate.name)")
            }
            Button {
                UISoundPlayer.shared.playDisclosure(.pane, isOpen: !isDrawerOpen)
                withAnimation(DS.Animation.controlSpring) { isDrawerOpen.toggle() }
            } label: {
                HStack(spacing: 3) {
                    Text(activeMate?.name ?? Mate.defaultName)
                        .font(DS.Fonts.control)
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                    Image(systemName: isDrawerOpen ? "chevron.left" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(DS.Colors.textTertiary)
                }
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(DS.Colors.surface2.opacity(0.9)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help(isDrawerOpen ? "Hide profile" : "Show profile")
            .accessibilityLabel(isDrawerOpen ? "Hide \(activeMate?.name ?? Mate.defaultName)'s profile" : "Show \(activeMate?.name ?? Mate.defaultName)'s profile")
            if let liveStatus {
                HStack(spacing: 5) {
                    Circle().fill(DS.Colors.success).frame(width: 5, height: 5)
                    Text(liveStatus).lineLimit(1).truncationMode(.tail)
                }
                .font(DS.Fonts.micro)
                .foregroundStyle(DS.Colors.textSecondary)
                .frame(maxWidth: 260)
                .id(liveStatus)
                .transition(.opacity)
                .accessibilityLabel("Now: \(liveStatus)")
            }
        }
        .animation(.easeOut(duration: 0.2), value: liveStatus)
        .padding(.top, 6)
    }

    private var headerTitles: some View {
        HStack(spacing: 10) {
            if let mate = activeMate {
                Button {
                    appearanceMate = mate
                } label: {
                    liveFace(mate, size: usesCompactLayout ? 28 : 32)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Edit character")
                .accessibilityLabel("Edit character for \(mate.name)")
            }
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    if let mate = activeMate { beginMateSettings(mate) }
                } label: {
                    Text(activeMate?.name ?? Mate.defaultName)
                        .font(DS.Fonts.title)
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Edit picture, details, and soul")
                .accessibilityLabel("Edit \(activeMate?.name ?? Mate.defaultName)")
                Text(activeMate?.job ?? Mate.defaultJob)
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)
            }
        }
    }

    private func transcript(_ proxy: ScrollViewProxy) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            // The action row under each message reserves its height even
            // while hidden, so the gap between messages can stay small.
            VStack(alignment: .leading, spacing: 20) {
                if let firstMoment = companionManager.currentChat.firstMoment {
                    // A new agent's first chat opens on its face, which
                    // hatches when the agent was just made.
                    if let mate = activeMate {
                        HatchingReveal(subject: mate.id.uuidString, side: 56) {
                            MateFaceView(mate: mate, size: 56)
                        }
                        .padding(.top, 8)
                        .accessibilityHidden(true)
                    }
                    Label(firstMoment.confirmation, systemImage: "checkmark.circle")
                        .font(DS.Fonts.caption)
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 12)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("HeyMate confirmation: \(firstMoment.confirmation)")
                }
                if companionManager.currentChat.messages.isEmpty
                    && companionManager.streamingAssistantText.isEmpty
                    && companionManager.streamingAssistantReel == nil
                    && companionManager.currentChat.firstMoment == nil {
                    emptyMate
                        .padding(.top, 36)
                }
                if messageWindow.hiddenCount > 0 {
                    Button("Earlier messages (\(messageWindow.hiddenCount))") {
                        extraRevealed += MateHomeLayout.messagePageSize
                    }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.control)
                    .foregroundColor(DS.Colors.textSecondary)
                    .pointerCursor()
                }
                ForEach(messageWindow.visible) { message in
                    if let run = linkedTask(for: message) {
                        finishedTaskRow(run, message: message)
                            .id(message.id)
                    } else {
                        messageRow(message, isLatest: message.id == messageWindow.visible.last?.id)
                            .id(message.id)
                    }
                }
                if let starter = companionManager.currentChat.firstMoment?.starter,
                   !companionManager.currentChat.messages.contains(where: { $0.role == .user }) {
                    firstMateStarter(starter)
                }
                if !companionManager.streamingAssistantText.isEmpty || companionManager.streamingAssistantReel != nil {
                    streamingRow
                        .id("mate-streaming")
                }
                ForEach(unplacedBrowserRuns) { run in
                    browserCard(run)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id("browser-\(run.id)")
                }
                if let activeWork = mateInbox.work.first(where: {
                    $0.chatID == companionManager.currentChat.id && $0.state == .running && $0.isVisible
                }) {
                    MateInboxWorkRow(work: activeWork)
                        .accessibilityIdentifier("mateAgent-activity")
                        .id("mateAgent-activity")
                } else if !visibleAgentActivity.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(visibleAgentActivity) { entry in
                            Label(entry.text, systemImage: "gearshape.2")
                                .font(DS.Fonts.caption)
                                .foregroundStyle(DS.Colors.textSecondary)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: 580, alignment: .leading)
                    // Give the changing progress rows a real AX container.
                    // Labelling a transparent VStack can forward the label
                    // back through its AppKit element during AX traversal.
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("mateAgent-activity")
                    .id("mateAgent-activity")
                }
                if companionManager.mateAgentRecoveredWorkChatIDs.contains(companionManager.currentChat.id) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Earlier HeyMate Agent work is still running. Its result will return to this chat. Stop it before starting another task.")
                            .font(DS.Fonts.caption)
                            .foregroundStyle(DS.Colors.textSecondary)
                        Button("Stop earlier HeyMate Agent work") {
                            companionManager.stopRecoveredMateAgentWork(chatID: companionManager.currentChat.id)
                        }
                        .dsCapsuleButtonStyle(.secondary)
                    }
                    .id("mateAgent-recovered-work")
                }
                if companionManager.mateAgentRecoveryBlockedChatIDs.contains(companionManager.currentChat.id) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The earlier task outcome could not be verified. No task was automatically replayed.")
                            .font(DS.Fonts.caption)
                            .foregroundStyle(DS.Colors.textSecondary)
                        Button("Start new conversation") { isConfirmingMateAgentRecoveryReset = true }
                            .dsCapsuleButtonStyle(.secondary)
                    }
                    .confirmationDialog("Start a new HeyMate Agent conversation?", isPresented: $isConfirmingMateAgentRecoveryReset, titleVisibility: .visible) {
                        Button("Start new conversation", role: .destructive) {
                            companionManager.startNewMateAgentConversationAfterUnverifiedRecovery(chatID: companionManager.currentChat.id)
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("The previous task outcome is unknown. This stops the owned HeyMate Agent backend, archives the old task as unverified and starts fresh runtime context for this chat. Existing native messages and files remain. Detached external actions are not proven stopped. No task is automatically replayed; send a new request only after reviewing the earlier work.")
                    }
                    .id("mateAgent-blocked-recovery")
                }
                ForEach(chatTasks.filter { !$0.status.isTerminal }) { run in
                    ChatTaskCard(run: run, mateName: taskMateName(run), manager: companionManager)
                        .id("task-\(run.id)")
                }
                if !unlinkedFinishedTasks.isEmpty {
                    Text("Finished work").font(DS.Fonts.caption.weight(.medium))
                        .foregroundStyle(DS.Colors.textTertiary)
                    ForEach(revealsEarlierTasks ? unlinkedFinishedTasks : Array(unlinkedFinishedTasks.prefix(6))) { run in
                        ChatTaskCard(run: run, mateName: taskMateName(run), manager: companionManager)
                            .id("task-\(run.id)")
                    }
                    if !revealsEarlierTasks && unlinkedFinishedTasks.count > 6 {
                        Button("Show earlier finished work (\(unlinkedFinishedTasks.count - 6))") {
                            revealsEarlierTasks = true
                        }.buttonStyle(.plain).font(DS.Fonts.caption)
                    }
                }
                ForEach(mateInbox.blockingItems.filter { item in
                    guard item.chatID == companionManager.currentChat.id else { return false }
                    if case .question = item.kind { return true }
                    return false
                }) { item in
                    MateInboxQuestionRow(
                        item: item,
                        answer: { companionManager.answerMateInboxItem(id: item.id, answer: $0) },
                        dismiss: { _ = mateInbox.resolve(id: item.id, summary: "Dismissed") }
                    )
                    .frame(maxWidth: 580, alignment: .leading)
                }
                Color.clear.frame(height: 1).id("mate-transcript-bottom")
            }
            .frame(maxWidth: MateHomeLayout.readingMeasure, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, usesCompactLayout ? 16 : 28)
            .padding(.top, 20)
            .padding(.bottom, 32)
            // Geometry reads rather than preferences: a preference set
            // inside the ScrollView never reached onPreferenceChange, so
            // "Latest" never showed and following never paused.
            .onGeometryChange(for: CGFloat.self) { geo in
                geo.frame(in: .named("mateTranscript")).maxY
            } action: { maxY in
                transcriptContentMaxY = maxY
                updateIsNearBottom()
            }
        }
        .coordinateSpace(name: "mateTranscript")
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            let wasFollowing = viewportHeight > 0 && isNearBottom
            viewportHeight = height
            if wasFollowing {
                scrollToLatest(proxy)
            } else {
                updateIsNearBottom()
            }
        }
        .onChange(of: companionManager.currentChat.messages.count) { _, _ in
            followLatest(proxy)
        }
        .onChange(of: companionManager.streamingAssistantText) { _, _ in
            followLatest(proxy)
        }
        .onChange(of: companionManager.streamingAssistantReel) { _, _ in
            followLatest(proxy)
        }
        .onChange(of: companionManager.focusedTaskRunID) { _, id in
            guard let id else { return }
            revealsEarlierTasks = true
            if let index = companionManager.currentChat.messages.firstIndex(where: { $0.taskRunID == id }) {
                extraRevealed = max(extraRevealed, companionManager.currentChat.messages.count - index)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(160))
                proxy.scrollTo("task-\(id)", anchor: .center)
                companionManager.focusedTaskRunID = nil
            }
        }
        .onChange(of: companionManager.currentChat.id) { _, _ in
            extraRevealed = 0
            revealsEarlierTasks = false
            isNearBottom = true
            scrollToLatestAfterLayout(proxy)
        }
        .onChange(of: companionManager.focusedMateResultMessageID, initial: true) { _, id in
            guard let id, let index = companionManager.currentChat.messages.firstIndex(where: { $0.id == id }) else { return }
            extraRevealed = max(extraRevealed, companionManager.currentChat.messages.count - index)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                guard companionManager.focusedMateResultMessageID == id else { return }
                proxy.scrollTo(id, anchor: .center)
                companionManager.focusedMateResultMessageID = nil
            }
        }
        .onAppear { scrollToLatestAfterLayout(proxy) }
        // Buttons inside an OpenUI reply send their words as the next
        // message, the same as a follow-up chip.
        .environment(\.chatReplyAction) { action in
            switch action {
            case .send(let text): _ = companionManager.sendTypedMessage(text)
            case .open(let url): NSWorkspace.shared.open(url)
            }
        }
    }

    private func latestButton(_ proxy: ScrollViewProxy) -> some View {
        Button {
            isNearBottom = true
            scrollToLatestAfterLayout(proxy)
        } label: {
            Label("Latest", systemImage: "arrow.down")
                .font(DS.Fonts.control)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(DS.Colors.surface3))
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .frame(maxWidth: MateHomeLayout.readingMeasure, alignment: .trailing)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, usesCompactLayout ? 16 : 28)
    }

    // MARK: Browser runs

    /// Each finished browser run sits above the first reply after it started.
    private var browserRecaps: [UUID: [ChatBrowserRun]] {
        let messages = companionManager.currentChat.messages
        var placed: [UUID: [ChatBrowserRun]] = [:]
        for run in browserRuns.runs(forChat: companionManager.currentChat.id) where !run.isLive {
            if let reply = messages.first(where: { $0.role != .user && $0.createdAt >= run.startedAt }) {
                placed[reply.id, default: []].append(run)
            }
        }
        return placed
    }

    /// The live run, and finished runs whose reply hasn't arrived yet.
    private var unplacedBrowserRuns: [ChatBrowserRun] {
        let messages = companionManager.currentChat.messages
        return browserRuns.runs(forChat: companionManager.currentChat.id).filter { run in
            run.isLive || !messages.contains { $0.role != .user && $0.createdAt >= run.startedAt }
        }
    }

    private func browserCard(_ run: ChatBrowserRun) -> some View {
        let chatRuns = browserRuns.runs(forChat: companionManager.currentChat.id)
        let answeredSince = companionManager.currentChat.messages.contains {
            $0.role == .user && $0.createdAt > (run.endedAt ?? .distantFuture)
        }
        return ChatBrowserRunCard(
            run: run,
            isLatest: chatRuns.last?.id == run.id && !answeredSince,
            onStop: { companionManager.cancelInFlightChatTurn() },
            onTakeOver: { BrowserBridge.shared.takeOver(run: run) },
            onReply: { _ = companionManager.sendTypedMessage($0) },
            needsExtensionReload: BrowserBridge.shared.extensionSendsNoPictures,
            onOpenExtensions: { BrowserBridge.shared.openSetup() }
        )
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    /// What the mate is doing right now, for the line under its name.
    private var liveStatus: String? {
        if let live = browserRuns.liveRun(forChat: companionManager.currentChat.id), let action = live.latest?.action {
            return action
        }
        return companionManager.isComposerStopVisible ? "Working" : nil
    }

    /// Live progress while a turn runs; once it ends only failures, stops
    /// and notices stay, since the reply itself says what was done.
    private var visibleAgentActivity: [MateAgentActivityEntry] {
        let entries = companionManager.isComposerStopVisible
            ? companionManager.mateAgentActivity
            : companionManager.mateAgentActivity.filter(\.persistsAfterTurn)
        return Array(entries.suffix(6))
    }

    private func followLatest(_ proxy: ScrollViewProxy) {
        guard MateHomeLayout.shouldFollowLatest(isNearBottom: isNearBottom) else { return }
        scrollToLatest(proxy)
    }

    private func updateIsNearBottom() {
        guard viewportHeight > 0 else { return }
        let near = transcriptContentMaxY - viewportHeight < 72
        if near != isNearBottom { isNearBottom = near }
    }

    /// Opening a chat scrolls before long replies have measured their
    /// height, which left the newest reply below the fold. Scroll again
    /// once layout has settled.
    private func scrollToLatestAfterLayout(_ proxy: ScrollViewProxy) {
        scrollToLatest(proxy)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000)
            scrollToLatest(proxy)
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        proxy.scrollTo("mate-transcript-bottom", anchor: .bottom)
    }

    private var emptyMate: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let mate = activeMate {
                Button {
                    appearanceMate = mate
                } label: {
                    liveFace(mate, size: 64)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Edit character")
                .accessibilityLabel("Edit character for \(mate.name)")
            }
            Text(isMainHeyMateActive ? "What can I take off your plate?" : (activeMate?.name ?? Mate.defaultName))
                .font(DS.Fonts.hero)
                .foregroundColor(DS.Colors.textPrimary)
            Text(activeMate?.job ?? Mate.defaultJob)
                .font(DS.Fonts.reading)
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let mate = activeMate {
                let starter = MateFirstMoment.starter(for: mate)
                Button {
                    typedMessageInput = starter.prompt
                    isComposerFocused = true
                } label: {
                    Text(starter.label)
                        .font(DS.Fonts.reading)
                        .foregroundColor(DS.Colors.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                                .fill(DS.Colors.surface2)
                        )
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .disabled(!typedMessageInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Add an editable message without sending")
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    private func firstMateStarter(_ starter: MateStarterSuggestion) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Button {
                    if let draft = companionManager.useMateStarterInComposer() {
                        typedMessageInput = draft
                        isComposerFocused = true
                    }
                } label: {
                    Label(starter.label, systemImage: "square.and.pencil")
                        .font(DS.Fonts.headline)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .disabled(!typedMessageInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Add an editable message without sending")
                .accessibilityIdentifier("mate-starter-use")
                Spacer(minLength: 8)
                Button("Not now") { companionManager.dismissMateStarter() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.caption)
                    .foregroundColor(DS.Colors.textSecondary)
                    .pointerCursor()
                    .accessibilityLabel("Dismiss starter suggestion")
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: DS.CornerRadius.medium).fill(DS.Colors.surface2))
        .padding(.top, 2)
    }

    private func dismissTaskUpdatesForEscape() {
        showsTaskUpdates = false
        Task { @MainActor in
            await Task.yield()
            if !showsTaskUpdates { isTaskUpdatesButtonFocused = true }
        }
    }

    private var taskUpdatesPopover: some View {
        TaskUpdatesPopover(manager: companionManager, inbox: mateInbox,
                           connectorApprovals: companionManager.connectorToolCoordinator,
                           focusedAttention: focusedAttention,
                           onOpened: { showsTaskUpdates = false },
                           onEscape: {
                               if let event = NSApp.currentEvent,
                                  companionManager.dismissTaskUpdatesForEscape(event) { return }
                               dismissTaskUpdatesForEscape()
                           })
            .id(focusedAttention?.id)
    }

    private var taskUpdateCount: Int {
        (inboxApprovalMateID == nil ? 0 : 1) + mateInbox.blockingItems.filter { item in
            companionManager.mates.contains { $0.id == item.mateID && !$0.archived }
        }.count + companionManager.agentRuns.filter { run in
            run.status.needsUser && run.chatOwner != nil && companionManager.mates.contains {
                $0.id == run.chatOwner?.mateID && !$0.archived
            }
        }.count
    }

    private var chatTasks: [AgentRun] {
        companionManager.agentRuns.filter {
            ChatTaskPresentation.belongs($0, to: companionManager.currentChat,
                                         defaultMateID: companionManager.mateDirectory.defaultMateID)
        }.sorted { $0.createdAt < $1.createdAt }
    }

    private func linkedTask(for message: ChatMessage) -> AgentRun? {
        guard message.role == .assistant, let id = message.taskRunID else { return nil }
        return chatTasks.first {
            $0.id == id && $0.status.isTerminal && $0.resultDeliveryKey == message.taskResultKey
        }
    }

    private var unlinkedFinishedTasks: [AgentRun] {
        let linked = Set(messageWindow.visible.compactMap { linkedTask(for: $0)?.id })
        // A reference on an earlier message page remains there instead of duplicating below.
        let allReferences = Set(companionManager.currentChat.messages.compactMap { message in
            linkedTask(for: message)?.id
        })
        return chatTasks.filter { $0.status.isTerminal && !linked.contains($0.id) && !allReferences.contains($0.id) }
            .sorted { ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt) }
    }

    private func taskMateName(_ run: AgentRun) -> String {
        companionManager.mates.first { $0.id == run.chatOwner?.mateID }?.name ?? "Agent"
    }

    private func finishedTaskRow(_ run: AgentRun, message: ChatMessage) -> some View {
        ChatMessageHoverRow { hovered in
            VStack(alignment: .leading, spacing: 6) {
                ForEach(browserRecaps[message.id] ?? []) { browserRun in browserCard(browserRun) }
                ChatTaskCard(run: run, mateName: taskMateName(run), manager: companionManager,
                             artifactPaths: companionManager.harnessReplyChrome[message.id]?.artifactPaths ?? [])
                    .id("task-\(run.id)")
                visualAnswerActions(message)
                ChatMessageActionBar(
                    text: message.visibleText, isUser: false,
                    isRevealed: hovered || message.id == messageWindow.visible.last?.id,
                    onEdit: nil,
                    onRegenerate: companionManager.precedingUserText(for: message.id) != nil ? {
                        companionManager.regenerateAssistantMessage(id: message.id)
                    } : nil,
                    onDelete: { companionManager.deleteMessage(id: message.id) }
                )
            }.frame(maxWidth: 580, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func messageRow(_ message: ChatMessage, isLatest: Bool) -> some View {
        let isUser = message.role == .user
        let canRegenerate = companionManager.precedingUserText(for: message.id) != nil
        return ChatMessageHoverRow { isHovered in
            HStack(alignment: .top, spacing: 0) {
                if isUser { Spacer(minLength: 48) }
                VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
                    if let names = message.attachmentNames, !names.isEmpty {
                        ForEach(names, id: \.self) { name in
                            Label(name, systemImage: "photo")
                                .font(DS.Fonts.body)
                                .foregroundColor(DS.Colors.textSecondary)
                        }
                    }
                    let shown = isUser ? MateChatDocuments.display(message.visibleText) : (body: message.visibleText, names: [String]())
                    if !shown.names.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(Array(shown.names.enumerated()), id: \.offset) { _, name in MateDocumentChip(name: name) }
                        }
                    }
                    if isUser {
                        if message.isDelegatedTask {
                            Label(message.taskSource.map { "Task from \($0)" } ?? "Delegated task", systemImage: "arrow.turn.down.right")
                                .font(DS.Fonts.caption)
                                .foregroundColor(DS.Colors.textTertiary)
                        }
                        Text(shown.body)
                            .font(DS.Fonts.reading)
                            .foregroundColor(DS.Colors.textPrimary)
                            .textSelection(.enabled)
                            .multilineTextAlignment(.leading)
                            .lineSpacing(3)
                            .lineLimit(!expandedMessageIDs.contains(message.id) && (message.visibleText.count > 650 || message.visibleText.components(separatedBy: "\n").count > 10) ? 10 : nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(UserBubbleSurface())
                            .overlay(alignment: .topTrailing) {
                                CueProp(kind: .paperPlane, bornAt: message.createdAt)
                                    .offset(x: 4, y: -4)
                            }
                            .cueMotion(.messageSent, bornAt: message.createdAt, anchor: .bottomTrailing)
                        if message.visibleText.count > 650 || message.visibleText.components(separatedBy: "\n").count > 10 {
                            Button(expandedMessageIDs.contains(message.id) ? "Show less" : "Read full message") {
                                if expandedMessageIDs.contains(message.id) { expandedMessageIDs.remove(message.id) }
                                else { expandedMessageIDs.insert(message.id) }
                            }
                            .buttonStyle(.plain)
                            .font(DS.Fonts.caption)
                            .foregroundColor(DS.Colors.textSecondary)
                        }
                        if message.isDelegatedTask {
                            DisclosureGroup("Execution context") {
                                ScrollView(.vertical) {
                                    Text(message.text)
                                        .font(DS.Fonts.caption)
                                        .foregroundColor(DS.Colors.textSecondary)
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxHeight: 180)
                            }
                            .disclosureGroupStyle(.ds)
                            .font(DS.Fonts.caption)
                            .foregroundColor(DS.Colors.textTertiary)
                        }
                    } else {
                        let work = message.taskResultKey.flatMap { key in
                            mateInbox.work.first { $0.resultKey == key && $0.chatID == companionManager.currentChat.id }
                        }
                        ForEach(browserRecaps[message.id] ?? []) { run in browserCard(run) }
                        let report = AgentReplyBlocks.extract(from: message.visibleText)
                        let shown = work == nil ? message.visibleText : report.spokenText
                        CueWordReveal(text: shown, bornAt: message.createdAt) { visibleWords in
                            ChatMarkdownText(text: shown, visibleWordCount: visibleWords)
                        }
                        .chatReplyBubble(unlessReel: shown)
                        .chatReplyCopyMenu(shown)
                        .cueMotion(.messageReceived, bornAt: message.createdAt, anchor: .topLeading)
                        .cueMotion(.question, part: .item(0), bornAt: message.createdAt, anchor: .topLeading)
                        visualAnswerActions(message)
                        ActiveDocumentReceipt(coverage: message.activeDocument, companionManager: companionManager, asTalk: false)
                        RoutineReceiptRows(ids: message.routineIDs, companionManager: companionManager)
                        if isLatest, !companionManager.isComposerStopVisible,
                           !companionManager.areReplyFollowUpsPaused,
                           !companionManager.dismissedReplyFollowUps.contains(message.id) {
                            ReplyFollowUpButtons(suggestions: message.followUpActions,
                                onSelect: { companionManager.selectReplyFollowUp($0, messageID: message.id, asTalk: false) },
                                onDismiss: { companionManager.dismissReplyFollowUp(message.id) },
                                onPresent: { companionManager.noteReplyFollowUpsPresented(message.id) })
                        }
                        if let work {
                            let paths = report.presentedArtifacts.filter {
                                $0.hasPrefix("/") && AgentWorkResults.verifiedFile(URL(fileURLWithPath: $0))
                            }
                            ForEach(Array(Set(paths).sorted().prefix(4)), id: \.self) { path in
                                Button {
                                    previewedFilePath = path
                                    if !presentsDetailsAsSheet { isDrawerOpen = true }
                                } label: {
                                    Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: "doc")
                                }
                                .font(DS.Fonts.caption)
                            }
                            MateInboxSteps(steps: work.steps)
                        }
                        if let chrome = companionManager.harnessReplyChrome[message.id] {
                            HarnessFollowUpRow(
                                actions: chrome.nextActions,
                                artifactPaths: chrome.artifactPaths.map { artifactURL(for: $0).path },
                                onAction: { phrase in
                                    _ = companionManager.sendTypedMessage(phrase)
                                },
                                onOpenArtifact: { path in
                                    let url = URL(fileURLWithPath: path)
                                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                                        NSWorkspace.shared.open(url)
                                    } else {
                                        previewedFilePath = path
                                    }
                                }
                            )
                        }
                    }
                    HStack(spacing: 6) {
                        Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                            .font(DS.Fonts.micro)
                            .foregroundColor(DS.Colors.textTertiary)
                            .monospacedDigit()
                    ChatMessageActionBar(
                        text: message.visibleText,
                        isUser: isUser,
                        isRevealed: isHovered || isLatest,
                        onEdit: isUser ? {
                            if let text = companionManager.editMessageInComposer(id: message.id) {
                                typedMessageInput = text
                                isComposerFocused = true
                            }
                        } : nil,
                        onRegenerate: !isUser && canRegenerate ? {
                            companionManager.regenerateAssistantMessage(id: message.id)
                        } : nil,
                        onDelete: { companionManager.deleteMessage(id: message.id) }
                    )
                    }
                }
                .frame(maxWidth: isUser ? 480 : 580, alignment: isUser ? .trailing : .leading)
                if !isUser { Spacer(minLength: 20) }
            }
        }
    }

    @ViewBuilder
    private func visualAnswerActions(_ message: ChatMessage) -> some View {
        if message.hasSavedVisualAnswer {
            HStack(spacing: 6) {
                Button("Replay") { companionManager.replayChatDrawing(messageID: message.id) }
                    .dsCapsuleButtonStyle(.secondary)
                Button("Inspect") { companionManager.replayChatDrawing(messageID: message.id, inspect: true) }
                    .dsCapsuleButtonStyle(.secondary)
            }
            .disabled(companionManager.isComposerStopVisible)
        }
    }

    private var streamingRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                if let reel = companionManager.streamingAssistantReel {
                    // Drawn stop by stop as the reply writes it; the words follow underneath.
                    ChatReelView(reel: reel)
                }
                if !companionManager.streamingAssistantText.isEmpty {
                    ChatMarkdownText(text: companionManager.streamingAssistantText)
                        .chatReplyBubble(unlessReel: companionManager.streamingAssistantText)
                }
                Label("Replying", systemImage: "ellipsis")
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textTertiary)
            }
            .frame(maxWidth: 580, alignment: .leading)
            Spacer(minLength: 20)
        }
    }

    private var hasBlobatarCompanion: Bool {
        activeMate.map { BlobatarCharacter.contains(MateFace.selectionToken(for: $0)) } ?? false
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isMainHeyMateActive {
                DraftRevisionReceipt(companionManager: companionManager)
            }
            if !imageAttachments.isEmpty {
                ChatAttachmentPreviewStrip(attachments: imageAttachments, remove: removeImageAttachment)
            }
            if !documentAttachments.isEmpty {
                MateDocumentChipStrip(documents: documentAttachments) { id in
                    documentAttachments.removeAll { $0.id == id }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    isComposerFocused = true
                } label: {
                    Text("To \(activeMate?.name ?? Mate.defaultName)")
                        .font(DS.Fonts.caption.weight(.semibold))
                        .foregroundStyle(DS.Colors.textSecondary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("l", modifiers: .command)
                .help("Focus message field (⌘L)")
                .padding(.horizontal, 12)
                .padding(.top, 8)
                TextField("Type a message…", text: $typedMessageInput, axis: .vertical)
                    .accessibilityLabel("Message \(activeMate?.name ?? Mate.defaultName)")
                    .textFieldStyle(.plain)
                    .font(DS.Fonts.reading)
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1...6)
                    .focused($isComposerFocused)
                    .onSubmit(sendTypedMessageFromInput)
                    .padding(.horizontal, 12)
                HStack(spacing: 6) {
                    Button { isShowingImageImporter = true } label: {
                        Image(systemName: "paperclip")
                            .font(DS.Glyph.regular)
                    }
                    .dsToolbarIconButtonStyle()
                    .help("Attach images or files")
                    .accessibilityLabel("Attach images or files")
                    // Silent mode means no mic, so hold-to-talk would only
                    // be a button that contradicts the mode.
                    if !companionManager.isSilentModeEnabled {
                        holdToTalkButton
                    }
                    voiceMenu
                    Spacer(minLength: 4)
                    DesktopComposerModelButton(companionManager: companionManager)
                    Button {
                        if companionManager.isComposerStopVisible {
                            companionManager.cancelInFlightChatTurn()
                        } else {
                            sendTypedMessageFromInput()
                        }
                    } label: {
                        Image(systemName: companionManager.isComposerStopVisible ? "stop.fill" : "arrow.up")
                            .font(DS.Glyph.large.weight(.semibold))
                            .foregroundColor(
                                companionManager.isComposerStopVisible || canSend
                                    ? DS.Colors.textOnAccent
                                    : DS.Colors.textTertiary
                            )
                            .frame(width: DS.ControlSize.large, height: DS.ControlSize.large)
                            .background(
                                Circle().fill(
                                    companionManager.isComposerStopVisible || canSend
                                        ? companionManager.themeColor
                                        : DS.Colors.surface3
                                )
                            )
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                    .disabled(!companionManager.isComposerStopVisible && !canSend)
                    .help(companionManager.isComposerStopVisible ? "Stop" : "Send (Return)")
                    .accessibilityLabel(companionManager.isComposerStopVisible ? "Stop" : "Send")
                }
                .foregroundColor(DS.Colors.textSecondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.hero, style: .continuous)
                    .fill(DS.Colors.surface2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.CornerRadius.hero, style: .continuous)
                    .stroke(
                        isImageDropTargeted || isComposerFocused
                            ? DS.Colors.accent.opacity(0.7)
                            : DS.Colors.borderSubtle,
                        lineWidth: 1
                    )
            )
            .shadow(color: Color.black.opacity(usesCompactLayout ? 0 : 0.16), radius: 18, y: 10)
            if let pending = companionManager.pendingDestructiveConfirmation {
                destructiveWorkConfirm(pending)
            } else if companionManager.isSilentModeSuggestionVisible {
                silentModeSuggestion
            }
            else if companionManager.isAnalyticsConsentNudgeVisible {
                analyticsConsentNudge
            }
            else if companionManager.isStarNudgeVisible {
                starNudge
            }
            if companionManager.isSilentModeEnabled {
                Label("Silent mode · replies stay on screen", systemImage: "speaker.slash.fill")
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textTertiary)
                    .accessibilityLabel("Silent mode is on. Replies stay on screen and are not spoken.")
            }
            if companionManager.isRecordingMeeting {
                Text("Meeting notes are on. Say stop meeting notes when you're done. Audio is not saved.")
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textSecondary)
            }
            if let notice = companionManager.openCodeTrainingNotice {
                openCodeTrainingConfirm(notice)
            } else if let status = composerStatus {
                Text(status)
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textTertiary)
            }
        }
    }

    // MARK: Jobs in chat

    /// This mate's jobs, newest first.
    private var activeMateJobs: [AgentRun] {
        guard let mate = activeMate else { return [] }
        return MateJobs.runs(
            for: mate,
            in: companionManager.agentRuns,
            owners: companionManager.mateRunOwners
        )
    }

    /// This agent's unfinished jobs from its other chats sit just above the
    /// composer; this chat's own jobs are cards in the transcript. A plan
    /// waiting on you opens right here to be read and approved, and running
    /// work shows its live step. Finished jobs report back as chat messages,
    /// so they need no row. Jobs that need you come first and are never
    /// hidden behind a "more" link.
    @ViewBuilder
    private var mateJobsStrip: some View {
        // Jobs this chat asked for already show as cards in the transcript.
        let unfinished = MateJobs.composerStrip(
            jobs: activeMateJobs,
            shownInTranscript: Set(chatTasks.map(\.id))
        )
        if !unfinished.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(unfinished) { run in
                    mateJobRow(run)
                        .transition(.asymmetric(
                            insertion: .identity,
                            removal: .cueExit(.jobClosed, reduceMotion: accessibilityReduceMotion)
                        ))
                }
            }
            .animation(.cueExit(.jobClosed, reduceMotion: accessibilityReduceMotion), value: unfinished.map(\.id))
            .frame(maxWidth: MateHomeLayout.readingMeasure, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, usesCompactLayout ? 12 : 20)
            .padding(.bottom, 8)
        }
    }

    private func mateJobRow(_ run: AgentRun) -> some View {
        let showsPlan = run.status == .awaitingPlanApproval
            && !run.planText.isEmpty
            && expandedPlanRunIDs.contains(run.id)
        let cueSubject = run.id.uuidString
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Group {
                    switch run.status {
                    case .awaitingPlanApproval:
                        Image(systemName: "checklist")
                    case .waitingForApproval:
                        Image(systemName: "hand.raised.fill")
                    default:
                        ProgressView().controlSize(.small)
                    }
                }
                .font(DS.Glyph.small)
                .foregroundColor(run.status.needsUser ? DS.Colors.warningText : DS.Colors.textSecondary)
                .frame(width: 18, height: 18)
                .cueMotion(.jobNeedsYou, subject: cueSubject)
                VStack(alignment: .leading, spacing: 1) {
                    Text(run.title)
                        .font(DS.Fonts.headline)
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                    Text(mateJobDetail(run))
                        .font(DS.Fonts.caption)
                        .foregroundColor(run.status.needsUser ? DS.Colors.warningText : DS.Colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                switch run.status {
                case .awaitingPlanApproval:
                    if !run.planText.isEmpty {
                        Button(showsPlan ? "Hide plan" : "Read plan") {
                            if showsPlan {
                                expandedPlanRunIDs.remove(run.id)
                            } else {
                                expandedPlanRunIDs.insert(run.id)
                            }
                        }
                        .dsCapsuleButtonStyle(.quiet, height: DS.ControlSize.small)
                    }
                    Button("Approve plan") { companionManager.approveAgentPlan(runID: run.id) }
                        .dsCapsuleButtonStyle(.primary, height: DS.ControlSize.small)
                        .help("Let this agent make the changes its plan describes")
                    Button("Dismiss") { companionManager.dismissAgentPlan(runID: run.id) }
                        .dsCapsuleButtonStyle(.quiet, height: DS.ControlSize.small)
                case .waitingForApproval:
                    Button("Allow") { companionManager.resolvePresentedApproval(run: run, approve: true) }
                        .dsCapsuleButtonStyle(.primary, height: DS.ControlSize.small)
                        .cueMotion(.permissionAsk, part: .prop, subject: cueSubject)
                    Button("Deny") { companionManager.resolvePresentedApproval(run: run, approve: false) }
                        .dsCapsuleButtonStyle(.quiet, height: DS.ControlSize.small)
                default:
                    if run.status == .running { LiveExecutionInputButton(run: run, manager: companionManager) }
                    Button("Stop") { companionManager.cancelAgent(runID: run.id) }
                        .dsCapsuleButtonStyle(.quiet, height: DS.ControlSize.small)
                        .help("Stop this work")
                }
            }
            if run.status == .waitingForApproval { AgentApprovalDetails(run: run) }
            if let delivery = run.liveInputDeliveries?.last(where: { $0.attemptID == run.detachedAttemptID }) {
                Text(delivery.summary).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
            }
            if showsPlan {
                ScrollView {
                    Text(run.planText)
                        .font(DS.Fonts.body)
                        .foregroundColor(DS.Colors.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .padding(9)
                .dsSurface(.inset)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .stroke(
                    run.status.needsUser ? DS.Colors.warning.opacity(0.45) : DS.Colors.borderSubtle,
                    lineWidth: 1
                )
        )
        .overlay {
            CueShimmer(subject: cueSubject)
                .clipShape(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous))
        }
        .cueGlow(.permissionAsk, subject: cueSubject, cornerRadius: DS.CornerRadius.medium)
        .overlay(alignment: .topTrailing) {
            CueProp(kind: .tapback, subject: cueSubject)
                .offset(x: 6, y: -6)
        }
        .cueMotion(.jobStarted, subject: cueSubject)
    }

    private func mateJobDetail(_ run: AgentRun) -> String {
        let status = MateJobs.statusLabel(for: run.status)
        switch run.status {
        case .awaitingPlanApproval:
            // An approval that could not start leaves the job here, so the
            // reason has to be on the row or the button looks dead.
            if !run.error.isEmpty { return "Couldn't start · \(run.error)" }
            return "\(status) · nothing has changed yet"
        case .waitingForApproval:
            let step = run.latestAction.trimmingCharacters(in: .whitespacesAndNewlines)
            return step.isEmpty ? "\(status) for the next step" : "\(status) · \(step)"
        default:
            let step = run.latestAction.trimmingCharacters(in: .whitespacesAndNewlines)
            return step.isEmpty ? status : "\(status) · \(step)"
        }
    }

    /// Compact chat summoned by the double-tap Control shortcut.
    private var isTypeSummonedSurface: Bool {
        isCompactLayout && shouldFocusComposerOnAppear
    }

    private var holdToTalkButton: some View {
        Image(systemName: isHoldingTalk ? "waveform" : "mic")
            .font(DS.Glyph.regular)
            .foregroundColor(
                isHoldingTalk ? DS.Colors.textOnAccent
                    : isHoveringTalk ? DS.Colors.textPrimary : DS.Colors.textSecondary
            )
            .frame(width: DS.ControlSize.regular, height: DS.ControlSize.regular)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(
                        isHoldingTalk ? companionManager.themeColor
                            : isHoveringTalk ? DS.Colors.surface2 : Color.clear
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous))
            .onHover { isHoveringTalk = $0 }
            .pointerCursor()
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !isHoldingTalk { beginHoldToTalk() }
                    }
                    .onEnded { _ in
                        endHoldToTalk()
                    }
            )
            .help("Hold to talk")
            .accessibilityLabel("Hold to talk")
    }

    /// Everything about hearing HeyMate, in one place: whether replies are
    /// read aloud, and live voice chat when the plan offers it. Two bare
    /// speaker and waveform icons beside the mic read as three mic buttons.
    private var voiceMenu: some View {
        let isSilent = companionManager.isSilentModeEnabled
        let isVoiceChatActive = companionManager.isSubscriptionVoiceChatActive
        return Menu {
            Toggle("Read replies aloud", isOn: Binding(
                get: { !companionManager.isSilentModeEnabled },
                set: { companionManager.isSilentModeEnabled = !$0 }
            ))
            if companionManager.offersContinuousVoiceChat && !isSilent {
                Divider()
                if isVoiceChatActive && companionManager.voiceState != .listening {
                    Button("Interrupt and talk") { companionManager.interruptSubscriptionVoiceChat() }
                }
                Button(isVoiceChatActive ? "Stop voice chat" : "Start voice chat") {
                    companionManager.toggleSubscriptionVoiceChat()
                }
            }
        } label: {
            Image(systemName: isVoiceChatActive ? "waveform" : isSilent ? "speaker.slash" : "speaker.wave.2")
                .font(DS.Glyph.regular)
                .foregroundColor(isVoiceChatActive ? DS.Colors.textOnAccent : DS.Colors.textSecondary)
                .frame(width: DS.ControlSize.regular, height: DS.ControlSize.regular)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(isVoiceChatActive ? companionManager.themeColor : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointerCursor()
        .help(isVoiceChatActive ? "Voice chat is on" : isSilent ? "Replies are silent" : "Replies are read aloud")
        .accessibilityLabel("Voice options")
    }

    /// Shown once after HeyMate answered out loud through the Mac's own
    /// speakers, where everyone nearby heard it too.
    private var silentModeSuggestion: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("HeyMate just answered out loud through your Mac's speakers. Switch to silent mode to type and read instead?")
                .font(DS.Fonts.micro)
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Keep talking") { companionManager.dismissSilentModeSuggestion() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textSecondary)
                    .pointerCursor()
                Button("Go silent") { companionManager.acceptSilentModeSuggestion() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundColor(companionManager.themeColor)
                    .pointerCursor()
            }
        }
    }

    /// Shown once, after HeyMate answers the user's first question. Analytics
    /// stays off unless the user taps Share.
    private var analyticsConsentNudge: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Help improve HeyMate? Share usage counts, linked by a random install ID. Never your messages, screenshots, or files. You can turn it off any time in Privacy & Data.")
                .font(DS.Fonts.micro)
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                // Both answers weigh the same: in Europe this is a real ask.
                Button("No thanks") { companionManager.dismissAnalyticsConsentNudge() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundColor(companionManager.themeColor)
                    .pointerCursor()
                Button("Share usage counts") { companionManager.acceptAnalyticsConsentNudge() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundColor(companionManager.themeColor)
                    .pointerCursor()
            }
        }
    }

    /// Shown once, after HeyMate has answered a few of the user's questions.
    private var starNudge: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Enjoying HeyMate? It's free and open source, and a star on GitHub helps other people find it.")
                .font(DS.Fonts.micro)
                .foregroundColor(DS.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Not now") { companionManager.dismissStarNudge() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textSecondary)
                    .pointerCursor()
                Button("Star on GitHub") { companionManager.acceptStarNudge() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundColor(companionManager.themeColor)
                    .pointerCursor()
            }
        }
    }

    private func destructiveWorkConfirm(_ pending: PendingDestructiveWork) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This would delete, overwrite, send, or spend. I'll only start it if you confirm.")
                .font(DS.Fonts.micro)
                .foregroundColor(DS.Colors.warningText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Cancel") { companionManager.cancelPendingDestructiveWork() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textSecondary)
                    .pointerCursor()
                Button("Do it") { companionManager.confirmPendingDestructiveWork() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundColor(DS.Colors.warningText)
                    .pointerCursor()
            }
        }
        .accessibilityIdentifier("destructive-work-confirm-\(pending.id.uuidString)")
    }

    private func openCodeTrainingConfirm(_ notice: OpenCodeTrainingNotice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(notice.detail)
                .font(DS.Fonts.micro)
                .foregroundColor(DS.Colors.warningText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button("Don't send") { companionManager.cancelOpenCodeTrainingSend() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.textSecondary)
                    .pointerCursor()
                Button("Send anyway") { companionManager.confirmOpenCodeTrainingSend() }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundColor(DS.Colors.warningText)
                    .pointerCursor()
            }
        }
    }

    private var canSend: Bool {
        (!typedMessageInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !imageAttachments.isEmpty
            || !documentAttachments.isEmpty)
            && companionManager.canAcceptTypedAgentTask
    }

    private var composerStatus: String? {
        if let attachmentErrorText { return attachmentErrorText }
        return companionManager.commandBarFeedback ?? companionManager.typedMessageBusyReason
    }

    private func sendTypedMessageFromInput() {
        guard canSend else { return }
        let text = MateChatDocuments.messageText(typedMessageInput, documents: documentAttachments)
        if companionManager.sendTypedMessage(text, imageAttachments: imageAttachments) {
            typedMessageInput = ""
            imageAttachments = []
            documentAttachments = []
            attachmentErrorText = nil
        }
    }

    private func beginHoldToTalk() {
        isHoldingTalk = true
        let attachments = imageAttachments
        let documents = documentAttachments
        let draftChat = companionManager.currentChat
        Task {
            await companionManager.voiceDictation.beginHoldToTalk(
                existingDraft: typedMessageInput,
                onDraftChange: { typedMessageInput = $0 },
                onInterrupted: { transcript, reason in
                    companionManager.saveInterruptedDictation(transcript, reason: reason, in: draftChat)
                },
                onSubmit: { finalText in
                    let trimmed = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty || !attachments.isEmpty || !documents.isEmpty else { return }
                    let text = MateChatDocuments.messageText(trimmed, documents: documents)
                    if companionManager.sendTypedMessage(text, imageAttachments: attachments) {
                        typedMessageInput = ""
                        imageAttachments = []
                        documentAttachments = []
                        attachmentErrorText = nil
                    } else {
                        typedMessageInput = finalText
                    }
                }
            )
        }
    }

    private func endHoldToTalk() {
        guard isHoldingTalk else { return }
        isHoldingTalk = false
        companionManager.voiceDictation.finishHoldToTalk()
    }

    private func handleImageImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            let picked = MateChatDocuments.classify(urls)
            if !picked.images.isEmpty { addImageFiles(picked.images) }
            if !picked.documents.isEmpty { addDocumentFiles(picked.documents) }
            if !picked.other.isEmpty {
                handDroppedFiles(picked.other, to: companionManager.activeMateID ?? companionManager.mateDirectory.defaultMateID)
            }
        case .failure(let error):
            attachmentErrorText = error.localizedDescription
        }
    }

    /// Files dropped on an agent: copied to its inbox and named in the chat
    /// box, where the person says what to do with them.
    private func handDroppedFiles(_ urls: [URL], to mateID: UUID) {
        attachmentErrorText = companionManager.handFiles(urls, toMate: mateID)
        typedMessageInput = companionManager.currentChat.draftText ?? ""
        isComposerFocused = true
    }

    /// Documents are copied into the mate's inbox now and named to the model
    /// by path when the message is sent.
    private func addDocumentFiles(_ urls: [URL]) {
        let mateID = companionManager.activeMateID ?? companionManager.mateDirectory.defaultMateID
        companionManager.ensureMateFolder(id: mateID)
        guard let path = companionManager.mates.first(where: { $0.id == mateID })?.folderPath else {
            attachmentErrorText = "This agent has no folder to put files in."
            return
        }
        let room = max(0, MateChatDocuments.maximumCount - documentAttachments.count)
        guard room > 0 else {
            attachmentErrorText = "Up to \(MateChatDocuments.maximumCount) files per message."
            return
        }
        let result = MateChatDocuments.attach(Array(urls.prefix(room)), into: URL(fileURLWithPath: path, isDirectory: true))
        documentAttachments += result.documents
        var problems = result.problems
        if urls.count > room { problems.append("Up to \(MateChatDocuments.maximumCount) files per message.") }
        attachmentErrorText = problems.first
        isComposerFocused = true
    }

    /// "Ask the mate about this" from the Files view: names the file in the chat box.
    private func askAboutFile(_ relativePath: String, in folderPath: String, mateID: UUID) {
        filesSheetMate = nil
        if (companionManager.activeMateID ?? companionManager.mateDirectory.defaultMateID) != mateID {
            companionManager.openMate(id: mateID)
        }
        let path = URL(fileURLWithPath: folderPath, isDirectory: true).appendingPathComponent(relativePath).path
        let typed = typedMessageInput.trimmingCharacters(in: .whitespacesAndNewlines)
        typedMessageInput = (typed.isEmpty ? "" : typed + "\n") + "About \(path): "
        isComposerFocused = true
    }

    private func addImageFiles(_ urls: [URL]) {
        attachmentErrorText = nil
        let availableSlots = max(0, ChatImageAttachment.maximumCount - imageAttachments.count)
        guard availableSlots > 0 else {
            attachmentErrorText = "Up to \(ChatImageAttachment.maximumCount) images per message."
            return
        }
        for url in urls.prefix(availableSlots) {
            do {
                imageAttachments.append(try ChatImageAttachment.load(from: url))
            } catch {
                attachmentErrorText = error.localizedDescription
            }
        }
        if urls.count > availableSlots {
            attachmentErrorText = "Up to \(ChatImageAttachment.maximumCount) images per message."
        }
    }

    /// The text field only pastes text, so a screenshot on the clipboard
    /// did nothing. When the chat box is focused and the clipboard holds an
    /// image (or copied image files) and no text, ⌘V attaches it instead.
    private func installImagePasteMonitor() {
        guard imagePasteMonitor == nil else { return }
        imagePasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard modifiers == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v",
                  isComposerFocused,
                  event.window?.isKeyWindow == true,
                  let content = ChatImagePaste.content(of: .general) else { return event }
            switch content {
            case .files(let urls):
                addImageFiles(urls)
            case .imageData(let data):
                addPastedImage(data)
            }
            return nil
        }
    }

    private func removeImagePasteMonitor() {
        if let imagePasteMonitor { NSEvent.removeMonitor(imagePasteMonitor) }
        imagePasteMonitor = nil
    }

    private func addPastedImage(_ data: Data) {
        attachmentErrorText = nil
        guard imageAttachments.count < ChatImageAttachment.maximumCount else {
            attachmentErrorText = "Up to \(ChatImageAttachment.maximumCount) images per message."
            return
        }
        do {
            imageAttachments.append(try ChatImageAttachment.make(from: data, fileName: "Pasted image"))
        } catch {
            attachmentErrorText = error.localizedDescription
        }
    }

    private func removeImageAttachment(_ id: UUID) {
        imageAttachments.removeAll { $0.id == id }
        attachmentErrorText = nil
    }

    // MARK: Drawer

    private var mateDrawer: some View {
        ScrollView {
            // A profile first: who this mate is, then what it runs on a
            // schedule, what it has made, and what it remembers.
            VStack(alignment: .leading, spacing: 22) {
                mateProfileHeader
                if let unread = activeMate?.unreadCount, unread > 0 {
                    Text(unread == 1 ? "1 unread routine result" : "\(unread) unread routine results")
                        .font(DS.Fonts.body.weight(.medium))
                        .foregroundColor(DS.Colors.warningText)
                }
                routinesSection
                filesSection
                jobsSection
                memorySection
                if let mate = activeMate, !mate.conductsOthers {
                    Divider()
                    Button("Delete agent…", role: .destructive) {
                        matePendingDelete = mate
                    }
                    .dsCapsuleButtonStyle(.destructive, height: DS.ControlSize.small)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(DS.Colors.surface1.opacity(0.94))
    }

    private var mateProfileHeader: some View {
        VStack(spacing: 10) {
            if !presentsDetailsAsSheet {
                HStack {
                    Button {
                        withAnimation(DS.Animation.controlSpring) { isDrawerOpen = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(DS.Glyph.small)
                    }
                    .dsToolbarIconButtonStyle(size: DS.ControlSize.small)
                    .help("Hide profile")
                    .accessibilityLabel("Hide profile")
                    Spacer()
                }
            }
            if let mate = activeMate {
                liveFace(mate, size: hasBlobatarCompanion ? 104 : 88)
                    .accessibilityHidden(true)
                Button {
                    beginMateSettings(mate)
                } label: {
                    // Personality, habits, routines and integrations live
                    // there, not only looks.
                    Label("Agent settings", systemImage: "gearshape")
                        .font(DS.Fonts.control)
                }
                .dsCapsuleButtonStyle(.secondary, height: DS.ControlSize.small)
                VStack(spacing: 3) {
                    Text(mate.name)
                        .font(DS.Fonts.title)
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                    Text(mate.job)
                        .font(DS.Fonts.body)
                        .foregroundColor(DS.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    if !mate.soul.isEmpty {
                        Text(mate.soul)
                            .font(DS.Fonts.caption)
                            .foregroundColor(DS.Colors.textTertiary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.top, 4)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// This mate's recent jobs, finished ones included, so "what did it do
    /// for me?" is answered next to the chat rather than on another page.
    private var jobsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Work")
                .font(DS.Fonts.sectionLabel)
                .foregroundColor(DS.Colors.textTertiary)
            let recent = activeMateJobs.prefix(5)
            if recent.isEmpty {
                Text("Ask this agent to make or change something and the work shows up here.")
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(recent) { run in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(run.title)
                        .font(DS.Fonts.bodyLarge.weight(.medium))
                        .foregroundColor(DS.Colors.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(MateJobs.statusLabel(for: run.status))
                        .font(DS.Fonts.caption.weight(.medium))
                        .foregroundColor(run.status.needsUser ? DS.Colors.warningText : DS.Colors.textTertiary)
                }
            }
        }
    }

    private var memorySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Memory")
                .font(DS.Fonts.sectionLabel)
                .foregroundColor(DS.Colors.textTertiary)
            TextField(
                "A short note only this agent keeps",
                text: memoryNoteBinding,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(DS.Fonts.bodyLarge)
            .lineLimit(2...5)
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(DS.Colors.surface2)
            )
        }
    }

    private var messageWindow: (hiddenCount: Int, visible: [ChatMessage]) {
        MateHomeLayout.visibleMessages(
            companionManager.currentChat.messages,
            extraRevealed: extraRevealed
        )
    }

    private func artifactURL(for path: String) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded) }
        if let folder = activeMate?.folderPath {
            return URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(expanded)
        }
        return URL(fileURLWithPath: expanded)
    }

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Files")
                    .font(DS.Fonts.sectionLabel)
                    .foregroundColor(DS.Colors.textTertiary)
                Spacer()
                if let mate = activeMate, mate.folderPath != nil {
                    Button("Show all") { filesSheetMate = mate }
                        .buttonStyle(.plain)
                        .font(DS.Fonts.control)
                        .foregroundColor(DS.Colors.textSecondary)
                        .pointerCursor()
                        .accessibilityLabel("Show all of \(mate.name)'s files")
                }
            }
            if let path = activeMate?.folderPath {
                let entries = MateWorkspace.files(in: path)
                if entries.isEmpty {
                    Text("This folder is empty.")
                        .font(DS.Fonts.body)
                        .foregroundColor(DS.Colors.textTertiary)
                }
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(entries) { entry in
                        MateArtifactCard(
                            path: entry.id,
                            name: entry.name,
                            isDirectory: entry.isDirectory,
                            onOpen: {
                                if entry.isDirectory {
                                    NSWorkspace.shared.open(URL(fileURLWithPath: entry.id))
                                } else {
                                    previewedFilePath = previewedFilePath == entry.id ? nil : entry.id
                                }
                            },
                            onDelete: entry.isDirectory ? nil : { filePendingDelete = entry.id }
                        )
                    }
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
                }
                .buttonStyle(.plain)
                .font(DS.Fonts.control)
                .foregroundColor(DS.Colors.textSecondary)
                .pointerCursor()
                Button("Remove folder from HeyMate") {
                    isConfirmingFolderRemoval = true
                }
                .buttonStyle(.plain)
                .font(DS.Fonts.control)
                .foregroundColor(DS.Colors.textSecondary)
                .pointerCursor()
            } else if let mate = activeMate, !mate.conductsOthers {
                Button("Create folder") {
                    companionManager.ensureMateFolder(id: mate.id)
                }
                .buttonStyle(.plain)
                .font(DS.Fonts.control)
                .foregroundColor(DS.Colors.textSecondary)
                .pointerCursor()
            } else {
                Text("An agent's folder is created when they start file work.")
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.textTertiary)
            }
            if let filesActionError {
                Text(filesActionError)
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.destructiveText)
            }
        }
        .confirmationDialog(
            "Delete this file?",
            isPresented: fileDeleteDialogPresented,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { deletePendingFile() }
            Button("Cancel", role: .cancel) { filePendingDelete = nil }
        } message: {
            Text("This file will be moved to the Trash.")
        }
        .confirmationDialog(
            "Remove this folder from HeyMate?",
            isPresented: $isConfirmingFolderRemoval,
            titleVisibility: .visible
        ) {
            Button("Remove folder from HeyMate") {
                forgetActiveMateFolder()
            }
            .keyboardShortcut(.defaultAction)
            Button("Move files to Trash", role: .destructive) {
                trashActiveMateFolder()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removing the folder keeps the files where they are. Move files to Trash only if you want those files moved to the Trash.")
        }
    }

    private var memoryNoteBinding: Binding<String> {
        Binding(
            get: { activeMate?.memoryNote ?? "" },
            set: { newValue in
                guard let id = activeMate?.id else { return }
                companionManager.updateMateMemory(id: id, note: newValue)
            }
        )
    }

    private var routinesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Routines")
                .font(DS.Fonts.sectionLabel)
                .foregroundColor(DS.Colors.textTertiary)
            RoutineAddField(companionManager: companionManager, mateID: activeMate?.id)
            let mine = companionManager.routines.filter { $0.mateID == activeMate?.id }
            if mine.isEmpty {
                Text("Nothing scheduled.")
                    .font(DS.Fonts.body)
                    .foregroundColor(DS.Colors.textTertiary)
            }
            ForEach(mine) { routine in
                routineRow(routine)
            }
        }
    }

    private func routineRow(_ routine: MateRoutine) -> some View {
        RoutineRow(
            routine: routine,
            showsMateName: false,
            mateName: companionManager.mates.first { $0.id == routine.mateID }?.name ?? Mate.defaultName,
            companionManager: companionManager
        )
    }

    private var pendingDeletionWarning: String { Mate.deletionWarning }

    private func confirmDeleteMate() {
        if let mate = matePendingDelete {
            companionManager.deleteMate(id: mate.id)
        }
        matePendingDelete = nil
    }

    private var rootDeleteDialogPresented: Binding<Bool> {
        Binding(
            get: { matePendingDelete != nil && !(presentsDetailsAsSheet && isDrawerOpen) },
            set: { presented in
                if !presented, !(presentsDetailsAsSheet && isDrawerOpen) {
                    matePendingDelete = nil
                }
            }
        )
    }

    private var sheetDeleteDialogPresented: Binding<Bool> {
        Binding(
            get: { matePendingDelete != nil && presentsDetailsAsSheet && isDrawerOpen },
            set: { presented in
                if !presented { matePendingDelete = nil }
            }
        )
    }

    private var archiveDialogPresented: Binding<Bool> {
        Binding(
            get: { matePendingArchive != nil },
            set: { presented in
                if !presented { matePendingArchive = nil }
            }
        )
    }

    private var fileDeleteDialogPresented: Binding<Bool> {
        Binding(
            get: { filePendingDelete != nil },
            set: { presented in
                if !presented { filePendingDelete = nil }
            }
        )
    }

    private func deletePendingFile() {
        guard let path = filePendingDelete else { return }
        do {
            try MateWorkspace.moveToTrash(path: path)
            if previewedFilePath == path { previewedFilePath = nil }
            filesActionError = nil
        } catch {
            filesActionError = "That file could not be moved to the Trash."
        }
        filePendingDelete = nil
    }

    private func forgetActiveMateFolder() {
        guard let id = activeMate?.id else { return }
        previewedFilePath = nil
        filesActionError = nil
        companionManager.forgetMateFolder(id: id)
    }

    private func trashActiveMateFolder() {
        guard let id = activeMate?.id else { return }
        previewedFilePath = nil
        if companionManager.trashMateFolder(id: id) {
            filesActionError = nil
        } else {
            filesActionError = "Those files could not be moved to the Trash."
        }
    }
}

struct ActiveDocumentReceipt: View {
    let coverage: ActiveDocumentContext.Coverage?
    @ObservedObject var companionManager: CompanionManager
    let asTalk: Bool

    var body: some View {
        if let coverage {
            VStack(alignment: .leading, spacing: 5) {
                Label(coverage.title, systemImage: "doc.text")
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(coverage.detail)
                    .font(DS.Fonts.caption)
                    .foregroundColor(DS.Colors.textSecondary)
                if companionManager.canContinueActiveDocument(coverage, asTalk: asTalk) {
                    Button("Read next section") {
                        companionManager.continueActiveDocument(coverage, asTalk: asTalk)
                    }
                    .dsCapsuleButtonStyle(.secondary)
                }
            }
            .padding(8)
            .dsSurface(.card)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Document used in this answer")
        }
    }
}

struct RoutineReceiptRows: View {
    let ids: [UUID]?
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        ForEach(ids ?? [], id: \.self) { id in
            if let routine = companionManager.routines.first(where: { $0.id == id }),
               let mate = companionManager.mates.first(where: { $0.id == routine.mateID && !$0.archived }) {
                RoutineRow(routine: routine, showsMateName: false, mateName: mate.name,
                           companionManager: companionManager, isConfirmation: true)
            } else {
                Text("Routine unavailable")
                    .font(DS.Fonts.caption)
                    .foregroundColor(DS.Colors.textSecondary)
            }
        }
    }
}

/// One routine with its controls, shared by saved receipts and mate settings.
struct RoutineRow: View {
    let routine: MateRoutine
    var showsMateName: Bool
    var mateName: String
    @ObservedObject var companionManager: CompanionManager
    var isConfirmation: Bool
    @State private var isEditing = false
    @State private var taskDraft = ""
    @State private var scheduleDraft = ""
    @State private var errorText: String?
    @State private var confirmingDelete = false

    init(
        routine: MateRoutine,
        showsMateName: Bool,
        mateName: String,
        companionManager: CompanionManager,
        isConfirmation: Bool = false
    ) {
        self.routine = routine
        self.showsMateName = showsMateName
        self.mateName = mateName
        self.companionManager = companionManager
        self.isConfirmation = isConfirmation
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsMateName {
                Text(mateName)
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundColor(DS.Colors.textTertiary)
                    .lineLimit(1)
            }
            if isEditing {
                editFields
            } else {
                Text(routine.task)
                    .font(DS.Fonts.headline)
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(isConfirmation ? nil : 2)
                Text(isConfirmation ? routine.schedule.summary : (routine.pausedReason ?? routine.schedule.summary))
                    .font(DS.Fonts.body)
                    .foregroundColor(isConfirmation || !routine.isPaused ? DS.Colors.textSecondary : DS.Colors.warningText)
                    .lineLimit(2)
                if isConfirmation {
                    Text(routine.isPaused ? (routine.pausedReason ?? "Paused") : "Next run \(routine.nextRunLabel())")
                        .font(DS.Fonts.caption)
                        .foregroundColor(routine.isPaused ? DS.Colors.warningText : DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    if let status = routine.lastStatusMessage, !status.isEmpty {
                        Text(status)
                            .font(DS.Fonts.body)
                            .foregroundColor(DS.Colors.textTertiary)
                            .lineLimit(3)
                    }
                    RoutineHistoryStrip(routine: routine)
                }
                HStack(spacing: 10) {
                    Button("Edit") { beginEditing() }
                    if !routine.isPaused {
                        Button("Pause") {
                            errorText = companionManager.pauseRoutine(id: routine.id) ? nil : "Couldn’t pause the routine."
                        }
                        if !isConfirmation { Button("Run now") { companionManager.runRoutineNow(id: routine.id) } }
                    } else {
                        Button("Resume") {
                            errorText = companionManager.resumeRoutine(id: routine.id) ? nil : "Couldn’t resume the routine."
                        }
                    }
                    if !isConfirmation {
                        Button("Delete") { confirmingDelete = true }
                        RoutineRunLimitMenu(routine: routine, companionManager: companionManager)
                    }
                }
                .font(DS.Fonts.control)
                .buttonStyle(.plain)
                .foregroundColor(DS.Colors.textSecondary)
                .pointerCursor()
            }
            if let errorText {
                Text(errorText)
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.destructiveText)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                .fill(DS.Colors.surface2)
        )
        .confirmationDialog("Delete this routine?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                errorText = companionManager.deleteRoutine(id: routine.id) ? nil : "Couldn’t delete the routine."
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var editFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Task", text: $taskDraft)
                .textFieldStyle(.plain)
                .font(DS.Fonts.bodyLarge)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.background)
                )
            TextField("every morning", text: $scheduleDraft)
                .textFieldStyle(.plain)
                .font(DS.Fonts.bodyLarge)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                        .fill(DS.Colors.background)
                )
                .onSubmit(save)
            HStack(spacing: 10) {
                Button("Save", action: save)
                Button("Cancel") {
                    errorText = nil
                    isEditing = false
                }
            }
            .font(DS.Fonts.control)
            .buttonStyle(.plain)
            .foregroundColor(DS.Colors.textSecondary)
            .pointerCursor()
        }
    }

    private func beginEditing() {
        taskDraft = routine.task
        scheduleDraft = routine.schedule.instructionPhrase
        errorText = nil
        isEditing = true
    }

    private func save() {
        if let message = companionManager.updateRoutine(
            id: routine.id,
            task: taskDraft,
            schedulePhrase: scheduleDraft
        ) {
            errorText = message
            return
        }
        errorText = nil
        isEditing = false
    }
}

struct RoutineAddField: View {
    @ObservedObject var companionManager: CompanionManager
    var mateID: UUID?
    @State private var draft = ""
    @State private var errorText: String?

    init(companionManager: CompanionManager, mateID: UUID?) {
        self.companionManager = companionManager
        self.mateID = mateID
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField("Check this every morning", text: $draft)
                    .textFieldStyle(.plain)
                    .font(DS.Fonts.bodyLarge)
                    .onSubmit(add)
                Button("Add", action: add)
                    .font(DS.Fonts.control)
                    .buttonStyle(.plain)
                    .pointerCursor()
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: DS.CornerRadius.small, style: .continuous)
                    .fill(DS.Colors.background)
            )
            if let errorText {
                Text(errorText)
                    .font(DS.Fonts.micro)
                    .foregroundColor(DS.Colors.destructiveText)
            }
        }
    }

    private func add() {
        guard let mateID else { return }
        guard let routine = RoutinePhraseParser.parse(
            draft,
            mateID: mateID,
            now: Date(),
            calendar: .current
        ) else {
            errorText = RoutinePhraseParser.invalidScheduleMessage
            return
        }
        guard companionManager.addRoutine(routine) else {
            errorText = "Couldn’t save the routine."
            return
        }
        draft = ""
        errorText = nil
    }
}

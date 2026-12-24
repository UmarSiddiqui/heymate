//
//  DayChatView.swift
//  HeyMate
//
//  Chat with one HeyMate: your days on warm paper, inside the same black
//  surface as the notch, Settings and Integrations. The rail on the left
//  lists the days and everything else HeyMate has. The answer is what you
//  read; your question is the small line above it. The notch's chat page is
//  this same thread without the rail.
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct DayChatView: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var connectors: ConnectorToolCoordinator
    @ObservedObject var inbox: MateInboxStore = .shared
    @ObservedObject private var browserRuns = ChatBrowserRuns.shared
    @ObservedObject private var settingsRouter = MateSettingsRouter.shared
    @ObservedObject private var usage = NotchUsageStore.shared
    @StateObject private var attachments = DayAttachments()
    var place: Place = .workspace
    /// The window's own close, minimize and zoom buttons sit over the rail.
    var clearsWindowButtons = false
    var onOpenSection: (DesktopSection) -> Void = { _ in }
    var onClose: (() -> Void)?
    var onDetach: (() -> Void)?
    var onAttach: (() -> Void)?

    enum Place { case notchPage, workspace }
    enum Page { case thread, ideas, usage }
    @State private var page: Page
    @State private var showsRail = false
    /// Every day there is, newest last. Worked out once per change.
    @State private var allDays: [Date] = []

    @State private var entries: [DayEntry] = []
    @State private var days: [DaySection] = []
    @State private var now = Date()
    @State private var query: String
    @State private var draft = ""
    @State private var notice: String?
    @State private var previewedFile: URL?
    @State private var visibleDay: Date?
    @State private var isAtEnd = true
    @State private var viewportHeight: CGFloat = 0
    @State private var target: UUID?
    @State private var flashing: UUID?
    @State private var answeringID: UUID?
    @State private var entryPendingDelete: DayEntry?
    @State private var isPickingFiles = false
    @State private var isDropTargeted = false
    @State private var isConfirmingFreshStart = false
    @State private var showsFiles = false
    @State private var settingsMate: Mate?
    @State private var settingsSection: MateSettingsSection = .profile
    @FocusState private var composing: Bool
    @FocusState private var searching: Bool
    @AppStorage(NotchUsageStore.reduceMotionKey) private var reducesNotchMotion = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private static let end = "day-end"
    nonisolated private static let space = "day-thread"
    static let secondaryInk = Color(hex: "#3A3936")

    init(companionManager: CompanionManager, inbox: MateInboxStore = .shared, place: Place = .workspace, page: Page = .thread,
         clearsWindowButtons: Bool = false, query: String = "", previewedFile: URL? = nil,
         onOpenSection: @escaping (DesktopSection) -> Void = { _ in }, onClose: (() -> Void)? = nil, onDetach: (() -> Void)? = nil,
         onAttach: (() -> Void)? = nil) {
        self.companionManager = companionManager
        connectors = companionManager.connectorToolCoordinator
        self.inbox = inbox
        self.place = place
        self.clearsWindowButtons = clearsWindowButtons
        self.onOpenSection = onOpenSection
        self.onClose = onClose
        self.onDetach = onDetach
        self.onAttach = onAttach
        _page = State(initialValue: page)
        _query = State(initialValue: query)
        _previewedFile = State(initialValue: previewedFile)
    }

    // MARK: What is going on

    private var phase: NotchWords.Phase {
        NotchWords.phase(companionManager.state, streaming: companionManager.streamingAssistantText)
    }
    private var isStill: Bool { reducesMotion || reducesNotchMotion }
    private var isFinding: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var asks: [NotchAsk] { NotchAsk.all(runs: companionManager.agentRuns, inbox: inbox.pendingItems) }
    private var working: [AgentRun] {
        companionManager.agentRuns.filter { !$0.status.isTerminal && !$0.status.needsUser }.sorted { $0.createdAt < $1.createdAt }
    }
    private var answering: NotchAsk? { asks.first { $0.id == answeringID && $0.takesWords } }

    /// Everything said, newest state included: the open chat may be ahead of
    /// what has been saved.
    private func refresh() {
        let open = [companionManager.currentChat, companionManager.heyMateTalkSession]
        let defaultID = companionManager.mateDirectory.defaultMateID
        let sessions = (open + companionManager.savedChats).filter { ($0.mateID ?? defaultID) == defaultID }
        now = Date()
        entries = DayThread.entries(in: sessions)
        allDays = DayThread.days(entries).map(\.id)
        let found = DayThread.matching(query, in: entries)
        days = DayThread.days(Array(found.suffix(limit)))
        hasEarlier = found.count > limit
    }

    var body: some View {
        switch place {
        case .notchPage:
            thread(isNarrow: true)
                .background { paper(cornerRadius: 0) }
                .modifier(OnPaper())
                .environment(\.dayOpensDrawings) { onOpenSection(.chat) }
                .modifier(DayChatSync(companionManager: companionManager, onThreadChanged: refresh, onOpenChatChanged: refresh,
                                      onDraftChanged: { _ in }, onFocusRequested: {}))
        case .workspace:
            workspace.modifier(sync).modifier(sheets)
        }
    }

    private static let railWidth: CGFloat = 216

    private var workspace: some View {
        GeometryReader { window in
            let fitsRail = window.size.width >= 720
            HStack(spacing: 0) {
                if fitsRail { rail.frame(width: Self.railWidth) }
                main(width: window.size.width - (fitsRail ? Self.railWidth : 10) - 10, hasRail: fitsRail)
                    .padding(.leading, fitsRail ? 0 : 10).padding(.trailing, 10).padding(.bottom, 10)
                    .padding(.top, clearsWindowButtons ? (fitsRail ? 10 : 38) : 4)
            }
            .frame(width: window.size.width, height: window.size.height)
            .overlay(alignment: .leading) {
                if !fitsRail, showsRail {
                    HStack(spacing: 0) {
                        rail.frame(width: Self.railWidth)
                            .background(Color.black)
                            .shadow(color: .black.opacity(0.4), radius: 18, x: 6)
                        Color.black.opacity(0.25).contentShape(Rectangle())
                            .onTapGesture { showsRail = false }
                            .accessibilityHidden(true)
                    }
                    .transition(.opacity)
                }
            }
        }
        .background(Color.black)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.companionMotionSuppressed, reducesNotchMotion)
        .preferredColorScheme(.dark)
        .animation(isStill ? nil : .easeOut(duration: 0.16), value: showsRail)
        .animation(isStill ? nil : .easeOut(duration: 0.16), value: page)
    }

    private func paper(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(DS.Colors.paper)
            .overlay { NotchDotGrid(color: .black.opacity(0.085), spacing: 16, radius: 0.9) }
    }

    @ViewBuilder
    private func main(width: CGFloat, hasRail: Bool) -> some View {
        switch page {
        case .thread:
            chat(isNarrow: width < 860, isTight: width < 640)
                .background { paper(cornerRadius: 0) }
                .modifier(OnPaper())
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(alignment: .topTrailing) { corner(hasRail: hasRail, onPaper: true).padding(12) }
        case .ideas:
            NotchTodayProposals(companionManager: companionManager, floating: true, standaloneCard: true,
                                onCloseHome: { page = .thread }, inbox: inbox)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 44).padding(.horizontal, 6)
                .overlay(alignment: .topTrailing) { corner(hasRail: hasRail, onPaper: false).padding(12) }
        case .usage:
            NotchUsageCard(companionManager: companionManager)
                .frame(maxWidth: 720, maxHeight: .infinity)
                .frame(maxWidth: .infinity)
                .padding(.top, 44)
                .overlay(alignment: .topTrailing) { corner(hasRail: hasRail, onPaper: false).padding(12) }
        }
    }

    private func chat(isNarrow: Bool, isTight: Bool) -> some View {
        VStack(spacing: 0) {
            if isNarrow {
                thread(isNarrow: isTight)
                if hasWork { work(isNarrow: true) }
            } else {
                HStack(alignment: .bottom, spacing: 0) {
                    thread(isNarrow: false)
                    if previewedFile != nil { Color.clear.frame(width: 490) }
                    else if hasWork { work(isNarrow: false) }
                }
            }
            composerArea
        }
        .overlay(alignment: .topTrailing) { if let previewedFile { sheet(previewedFile, isNarrow: isNarrow) } }
        .dropDestination(for: URL.self) { urls, _ in
            attach(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(DS.Colors.paperInk, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Keeping up

    private var sync: some ViewModifier {
        DayChatSync(companionManager: companionManager, onThreadChanged: refresh, onOpenChatChanged: {
            companionManager.recoverMateAgentChatIfNeeded(chatID: companionManager.currentChat.id)
            draft = companionManager.currentChat.draftText ?? ""
            refresh()
        }, onDraftChanged: { if $0 != draft { draft = $0 } }, onFocusRequested: focusRequested)
    }

    /// A notification, a card or the notch asked for one moment in the thread.
    private func focusRequested() {
        guard let id = companionManager.focusedMateResultMessageID ?? companionManager.focusedTaskRunID else { return }
        let isRun = companionManager.focusedMateResultMessageID == nil
        companionManager.focusedMateResultMessageID = nil
        companionManager.focusedTaskRunID = nil
        refresh()
        let entry = entries.last { isRun ? $0.me?.taskRunID == id : $0.messageIDs.contains(id) }
        if let entry { jump(to: entry.id) }
    }

    private func jump(to id: UUID) {
        query = ""
        page = .thread
        if let index = entries.firstIndex(where: { $0.id == id }) { limit = max(limit, entries.count - index + 6) }
        refresh()
        target = id
    }

    // MARK: Rail

    /// The days, and one labelled row for everything else. Nothing is behind
    /// a menu.
    private var rail: some View {
        let current = isAtEnd ? allDays.last : visibleDay.flatMap { allDays.contains($0) ? $0 : nil } ?? allDays.last
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(DS.Glyph.small).foregroundStyle(DS.Colors.textSecondary)
                    TextField("", text: $query, prompt: Text("Search").foregroundStyle(DS.Colors.textSecondary))
                        .textFieldStyle(.plain)
                        .font(DS.Fonts.bodyLarge)
                        .focused($searching)
                        .onExitCommand { query = ""; composing = true }
                        .accessibilityLabel("Find anything you said")
                    if isFinding {
                        Button { query = "" } label: {
                            Image(systemName: "xmark").font(DS.Glyph.micro).frame(width: 22, height: 22).contentShape(Circle())
                        }
                        .buttonStyle(.plain).pointerCursor()
                        .help("Clear search").accessibilityLabel("Clear search")
                    }
                }
                .padding(.leading, 10).padding(.trailing, 4)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous).fill(DS.Colors.surface2))
                Button {
                    companionManager.startNewChat()
                    page = .thread
                    notice = "fresh start. I won't read back past this."
                    composing = true
                } label: { Image(systemName: "square.and.pencil").font(DS.Glyph.regular) }
                    .dsToolbarIconButtonStyle()
                    .keyboardShortcut("n", modifiers: .command)
                    .help("Start a fresh topic. Your days stay; HeyMate stops carrying the earlier conversation into its answers.")
                    .accessibilityLabel("Start a fresh topic")
            }
            .padding(.horizontal, 10)
            .padding(.top, clearsWindowButtons ? 44 : 10)
            .padding(.bottom, 10)
            .background {
                Button("Find") { showsRail = true; searching = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true)
            }

            ScrollView {
                LazyVStack(spacing: 1) {
                    if allDays.last.map({ !Calendar.current.isDate($0, inSameDayAs: now) }) ?? true {
                        // Nothing said yet today: the row still takes you to the end.
                        DayRailRow(title: "today", isSelected: false) { page = .thread; scrollToEnd.toggle(); composing = true }
                    }
                    ForEach(allDays.reversed(), id: \.self) { day in
                        DayRailRow(title: DayThread.tabTitle(day, now: now), isSelected: page == .thread && day == current && !isFinding) { show(day) }
                    }
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.never)

            Rectangle().fill(DS.Colors.hairline).frame(height: 1).padding(.horizontal, 14).accessibilityHidden(true)
            VStack(spacing: 1) {
                SettingsSidebarItem(title: "Today’s ideas", symbolName: "lightbulb", isSelected: page == .ideas, badge: ideaCount) { open(.ideas) }
                SettingsSidebarItem(title: "AI usage", symbolName: "gauge.with.needle", isSelected: page == .usage,
                                    detail: usage.tightestHeadline) { open(.usage) }
                if companionManager.heyMate?.folderPath != nil {
                    SettingsSidebarItem(title: "Files", symbolName: "folder") { showsRail = false; showsFiles = true }
                }
                ForEach(DesktopSection.sidebarSections) { section in
                    SettingsSidebarItem(title: section.displayName, symbolName: section.symbolName) { onOpenSection(section) }
                }
                SettingsSidebarItem(title: "Show as a chat list", symbolName: "list.bullet") {
                    UserDefaults.standard.set(true, forKey: CompanionManager.showsChatsAsListKey)
                }
            }
            .padding(8)
        }
        .foregroundStyle(DS.Colors.textPrimary)
    }

    private var ideaCount: Int {
        let active = Set(companionManager.mates.filter { !$0.archived }.map(\.id))
        return MateInboxItem.todayProposals(in: inbox.items, for: active).count
    }

    private func open(_ target: Page) {
        page = target
        showsRail = false
    }

    /// Reading out loud, a window of its own, and back into the notch.
    private func corner(hasRail: Bool, onPaper: Bool) -> some View {
        let isSilent = companionManager.isSilentModeEnabled
        return HStack(spacing: 2) {
            if !hasRail { cornerButton("sidebar.left", "Days and more", onPaper) { showsRail.toggle() } }
            cornerButton(isSilent ? "speaker.slash" : "speaker.wave.2", isSilent ? "Silent. Click to hear answers" : "Answers are spoken. Click for silent", onPaper) {
                companionManager.isSilentModeEnabled.toggle()
            }
            if let onDetach { cornerButton("macwindow.on.rectangle", "Open in its own window", onPaper, action: onDetach) }
            if let onAttach { cornerButton("rectangle.topthird.inset.filled", "Put it back in the notch", onPaper, action: onAttach) }
            if let onClose {
                cornerButton("chevron.up", "Fold back into the notch", onPaper, action: onClose)
                    .keyboardShortcut("w", modifiers: .command)
            }
        }
        .padding(2)
        .background(Capsule(style: .circular).fill(onPaper ? DS.Colors.paper : .clear))
    }

    private func cornerButton(_ symbol: String, _ label: String, _ onPaper: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(DS.Glyph.regular)
                .foregroundStyle(onPaper ? DS.Colors.paperInk : DS.Colors.textSecondary)
                .frame(width: 30, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(NotchPressStyle()).pointerCursor().help(label).accessibilityLabel(label)
    }

    private func show(_ day: Date) {
        page = .thread
        showsRail = false
        query = ""
        visibleDay = day
        if day == allDays.last { target = nil; scrollToEnd.toggle(); return }
        if let first = entries.first(where: { Calendar.current.isDate($0.date, inSameDayAs: day) }) {
            opensDay = true
            jump(to: first.id)
        }
    }

    @State private var scrollToEnd = false
    @State private var scroll = DayScroll()
    /// How many of the latest moments are laid out; "show earlier" adds more.
    @State private var limit = 20
    @State private var hasEarlier = false
    /// The jump is to a day's start, just under its title, not to one moment.
    @State private var opensDay = false

    // MARK: Thread

    private func thread(isNarrow: Bool) -> some View {
        let gutter: CGFloat = isNarrow ? 62 : 92
        let titleHeight = Self.titleHeight(isNarrow: isNarrow)
        let newest = entries.last { $0.you != nil }?.id
        return ScrollViewReader { reader in
            ScrollView {
                // Not lazy: the thread opens at its end and jumps to moments,
                // and both need real heights. `limit` keeps it short instead.
                VStack(alignment: .leading, spacing: 0) {
                    if hasEarlier {
                        Button("show earlier") { showEarlier(reader) }
                            .buttonStyle(NotchTalkButtonStyle(kind: .outline))
                            .padding(.leading, isNarrow ? 24 : 44).padding(.vertical, 20)
                    }
                    if isFinding, days.isEmpty {
                        Text("never came up. try another word.")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .padding(.horizontal, 44).padding(.top, 60)
                    } else if entries.isEmpty {
                        welcome
                        liveRow(gutter: gutter)
                        nowLine(gutter: gutter)
                    }
                    ForEach(days) { day in
                        section(day, gutter: gutter, newest: newest, isNarrow: isNarrow, isLast: day.id == days.last?.id && !isFinding)
                    }
                    Color.clear.frame(height: 14).id(Self.end)
                }
                .frame(maxWidth: .infinity, minHeight: viewportHeight, alignment: isFinding ? .topLeading : .bottomLeading)
                .onGeometryChange(for: DayScroll.self) { geometry in
                    let seen = geometry.bounds(of: .named(Self.space)) ?? .zero
                    return DayScroll(content: geometry.size.height, viewport: seen.height, past: seen.maxY - geometry.size.height)
                } action: { now in
                    let grew = now.content != scroll.content || now.viewport != scroll.viewport
                    scroll = now
                    if now.past > -90 {
                        if !isAtEnd { isAtEnd = true }
                    } else if grew, isAtEnd, target == nil, !isFinding {
                        // A reply, drawing or resize moved the end, not the person.
                        Task { @MainActor in reader.scrollTo(Self.end, anchor: .bottom) }
                    } else if !grew, isAtEnd {
                        isAtEnd = false
                    }
                }
            }
            .coordinateSpace(name: Self.space)
            .clipped()
            .defaultScrollAnchor(.bottom)
            .scrollContentBackground(.hidden)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
            .onAppear { settle(reader) }
            .onChange(of: target) { _, id in
                guard let id else { return }
                let isDay = opensDay
                // Just under the day's title, or with some of the day above it.
                let anchor = UnitPoint(x: 0, y: isDay ? titleHeight / max(viewportHeight, 200) : 0.3)
                opensDay = false
                isAtEnd = false
                Task { @MainActor in
                    // The full thread has to be back before it can be scrolled.
                    try? await Task.sleep(for: .milliseconds(80))
                    reader.scrollTo(id, anchor: anchor)
                    target = nil
                    guard !isDay else { return }
                    flashing = id
                    try? await Task.sleep(for: .seconds(1.6))
                    if flashing == id { flashing = nil }
                }
            }
            .onChange(of: query) { _, _ in refresh() }
            .onChange(of: isFinding) { _, finding in if !finding, target == nil { settle(reader) } }
            .onChange(of: scrollToEnd) { _, _ in settle(reader) }
            .onChange(of: entries.last?.messageIDs) { old, new in
                // What you just said always comes into view; a reply only
                // follows when you were already at the end.
                if isAtEnd || entries.last?.me == nil, old != new { settle(reader) }
            }
            .environment(\.chatReplyAction) { action in
                switch action {
                case .send(let text): send(text)
                case .open(let url): NSWorkspace.shared.open(url)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func settle(_ reader: ScrollViewProxy) {
        guard !isFinding else { return }
        isAtEnd = true
        Task { @MainActor in
            // Once the new row is laid out.
            for wait in [20, 150] {
                try? await Task.sleep(for: .milliseconds(wait))
                if isAtEnd, target == nil, !isFinding { reader.scrollTo(Self.end, anchor: .bottom) }
            }
        }
    }

    private func showEarlier(_ reader: ScrollViewProxy) {
        let first = days.first?.entries.first?.id
        limit += 40
        isAtEnd = false
        refresh()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            if let first { reader.scrollTo(first, anchor: UnitPoint(x: 0, y: 0.3)) }
        }
    }

    /// A day under its name. The name stays at the top while the day is on
    /// screen, and the next day pushes it out.
    private func section(_ day: DaySection, gutter: CGFloat, newest: UUID?, isNarrow: Bool, isLast: Bool) -> some View {
        let titleHeight = Self.titleHeight(isNarrow: isNarrow)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(day.entries) { entry in
                Color.clear.frame(height: 0).id(entry.id)
                row(entry, gutter: gutter, isNewest: entry.id == newest && !isFinding)
                    .onGeometryChange(for: Bool.self) { geometry in
                        let frame = geometry.frame(in: .named(Self.space))
                        return frame.minY <= 100 && frame.maxY > 100
                    } action: { if $0 { visibleDay = day.id } }
            }
            if isLast {
                liveRow(gutter: gutter)
                nowLine(gutter: gutter)
            }
        }
        .padding(.top, titleHeight)
        // The latest day has the window to itself, with its last words down
        // by the message box.
        .frame(maxWidth: .infinity, minHeight: isLast ? max(0, viewportHeight - 14) : nil, alignment: .bottomLeading)
        .overlay(alignment: .top) {
            Color.clear.overlay(alignment: .top) { title(day.id, height: titleHeight, isNarrow: isNarrow) }
                .visualEffect { content, geometry in
                    let frame = geometry.frame(in: .named(Self.space))
                    return content.offset(y: min(max(0, -frame.minY), max(0, frame.height - titleHeight)))
                }
        }
    }

    private static func titleHeight(isNarrow: Bool) -> CGFloat { isNarrow ? 54 : 66 }

    private func title(_ day: Date, height: CGFloat, isNarrow: Bool) -> some View {
        Text(DayThread.title(day, now: now))
            .font(.system(size: isNarrow ? 30 : 38, weight: .bold, design: .rounded))
            .tracking(-0.9)
            .padding(.leading, isNarrow ? 22 : 34).padding(.top, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height, alignment: .top)
            .background {
                LinearGradient(stops: [.init(color: DS.Colors.paper, location: 0.8), .init(color: DS.Colors.paper.opacity(0), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ entry: DayEntry, gutter: CGFloat, isNewest: Bool) -> some View {
        let isTalk = entry.chatID == companionManager.heyMateTalkSession.id
        let isOpenChat = entry.chatID == companionManager.currentChat.id
        let isLast = entry.id == entries.last?.id
        let hasTools = place == .workspace
        return DayRow(
            entry: entry, gutter: gutter, isNewest: isNewest, isLast: isLast, isFlashing: flashing == entry.id,
            isOpenChat: isOpenChat, isLive: isLast && entry.me == nil && (isOpenChat || isTalk), query: isFinding ? query : "",
            canEdit: hasTools && isNewest && isOpenChat,
            canAskAgain: hasTools && isLast && isOpenChat && entry.me.flatMap { companionManager.precedingUserText(for: $0.id) } != nil,
            canDelete: hasTools,
            namedFiles: entry.me.flatMap { companionManager.harnessReplyChrome[$0.id]?.artifactPaths } ?? [],
            companionManager: companionManager,
            onJump: { jump(to: entry.id) },
            onPreview: { file in if hasTools { previewedFile = file } else { NSWorkspace.shared.open(file) } },
            onEdit: {
                guard let id = entry.you?.id, let text = companionManager.editMessageInComposer(id: id) else { return }
                draft = text
                composing = true
            },
            onAgain: { if let id = entry.me?.id { companionManager.regenerateAssistantMessage(id: id) } },
            onDelete: { entryPendingDelete = entry })
            // Everything in the app publishes through one object, many times
            // a second while HeyMate talks. A row that hasn't changed is left alone.
            .equatable()
    }

    /// A reply that has nothing above it to sit under, such as a second one
    /// to the same question, and pages HeyMate is working on right now.
    @ViewBuilder
    private func liveRow(gutter: CGFloat) -> some View {
        let isUnder = entries.last.map {
            $0.me == nil && ($0.chatID == companionManager.currentChat.id || $0.chatID == companionManager.heyMateTalkSession.id)
        } ?? false
        if !isUnder, !companionManager.streamingAssistantText.isEmpty {
            DayReply(text: companionManager.streamingAssistantText, isNewest: true)
                .padding(.leading, gutter + 40).padding(.trailing, 28).padding(.bottom, 24)
                .frame(maxWidth: gutter + 40 + 640, alignment: .leading)
        }
        if let live = browserRuns.liveRun(forChat: companionManager.currentChat.id) {
            DayBrowserCard(run: live, isLatest: true, companionManager: companionManager)
                .padding(.leading, gutter + 40).padding(.trailing, 28).padding(.bottom, 24)
                .frame(maxWidth: gutter + 40 + 640, alignment: .leading)
        }
    }

    private func nowLine(gutter: CGFloat) -> some View {
        HStack(spacing: 12) {
            NotchFace(mate: companionManager.heyMate, size: 44,
                      expression: NotchFace.expression(state: companionManager.state,
                                                       streaming: !companionManager.streamingAssistantText.isEmpty,
                                                       isWorking: !working.isEmpty,
                                                       needsYou: !asks.isEmpty || connectors.pendingRequest != nil))
            Text(mood).font(.system(size: 15)).foregroundStyle(Self.secondaryInk).lineLimit(2)
        }
        .padding(.leading, gutter - 8).padding(.trailing, 28)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var mood: String {
        switch phase {
        case .listening: return "listening"
        case .thinking: return companionManager.mateAgentActivity.last.map { NotchWords.oneLine($0.text, limit: 90) } ?? "thinking"
        case .answering: return "answering"
        case .resting:
            guard let run = working.last else { return "now" }
            return NotchWords.oneLine(run.latestAction.isEmpty ? run.statusLine : run.latestAction, limit: 90)
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("what do you need?").font(.system(size: 38, weight: .bold, design: .rounded)).tracking(-0.9)
            HStack(spacing: 10) {
                ForEach(["what's on my screen?", "what's left today?"], id: \.self) { text in
                    Button(text) { send(text) }.buttonStyle(NotchTalkButtonStyle(kind: .outline))
                }
            }
        }
        .padding(.leading, 44).padding(.bottom, 40)
    }

    // MARK: Work beside the thread

    private var hasWork: Bool { connectors.pendingRequest != nil || !asks.isEmpty || !working.isEmpty }

    @ViewBuilder
    private func work(isNarrow: Bool) -> some View {
        let cards = VStack(spacing: 20) {
            if let request = connectors.pendingRequest {
                TalkCallCard(companionManager: companionManager, request: request, titled: true).modifier(DayLean(isNarrow ? 0 : 0.7))
            }
            ForEach(Array(asks.enumerated()), id: \.element.id) { index, ask in
                TalkAskCard(companionManager: companionManager, ask: ask, small: ask.words(companionManager).small,
                            title: ask.words(companionManager).big, room: 180,
                            onAnswer: { answer(ask.id, $0) },
                            onOpenChat: { companionManager.openHeyMateThread($0); composing = true },
                            changeLabel: "change it",
                            onAnswerInWords: { answeringID = ask.id; companionManager.notchAnswerID = ask.id; composing = true })
                    .modifier(DayLean(isNarrow ? 0 : index.isMultiple(of: 2) ? 1.1 : -0.6))
            }
            ForEach(working) { run in
                TalkJobCard(companionManager: companionManager, run: run, titled: true, color: DS.Colors.atWork) { notice = $0 }
                    .modifier(DayLean(isNarrow ? 0 : -0.8))
            }
        }
        if isNarrow {
            NotchFittedScroll(limit: 240) { cards.padding(.horizontal, 24).padding(.vertical, 12) }
                .overlay(alignment: .top) { Rectangle().fill(.black.opacity(0.1)).frame(height: 2) }
        } else {
            ScrollView {
                cards.padding(.leading, 6).padding(.trailing, 30).padding(.vertical, 22)
                    .frame(minHeight: viewportHeight, alignment: .bottom)
            }
            .scrollIndicators(.automatic)
            .defaultScrollAnchor(.bottom)
            .frame(width: 350)
        }
    }

    private func answer(_ id: UUID, _ text: String) {
        let sent = companionManager.answerMateInboxItem(id: id, answer: text)
        if sent, answeringID == id { stopAnswering() }
        notice = sent ? "got it. carrying on." : "I couldn't pass that on. try again."
    }

    private func stopAnswering() {
        answeringID = nil
        companionManager.notchAnswerID = nil
    }

    private func sheet(_ file: URL, isNarrow: Bool) -> some View {
        MateDocumentPreview(path: file.path, onClose: { previewedFile = nil })
            .environment(\.dsInk, .paper)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white).shadow(color: Color(hex: "#3C280A").opacity(0.35), radius: 25, y: 14) }
            .frame(maxWidth: isNarrow ? .infinity : 470)
            .rotationEffect(.degrees(isStill || isNarrow ? 0 : 0.5))
            .padding(.leading, 12).padding(.trailing, isNarrow ? 12 : 22).padding(.top, 52).padding(.bottom, 96)
            .transition(.move(edge: .trailing).combined(with: .opacity))
    }

    // MARK: Composer

    private var hasDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (!attachments.isEmpty && answering == nil)
    }

    private var composerArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            DayPrompts(companionManager: companionManager, onFreshStart: { isConfirmingFreshStart = true })
            if !attachments.images.isEmpty { ChatAttachmentPreviewStrip(attachments: attachments.images) { attachments.removeImage($0) } }
            if !attachments.documents.isEmpty { MateDocumentChipStrip(documents: attachments.documents) { attachments.removeDocument($0) } }
            if let answering {
                HStack(spacing: 10) {
                    Text("answering: \(answering.title)").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Button("never mind", action: stopAnswering).buttonStyle(NotchTalkButtonStyle(kind: .plain))
                }
                .padding(.leading, 28)
            }
            if let line = attachments.problem ?? notice ?? companionManager.commandBarFeedback ?? status {
                Text(line).font(.system(size: 14)).foregroundStyle(Self.secondaryInk).padding(.leading, 22)
                    .fixedSize(horizontal: false, vertical: true)
            }
            composer
        }
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 16)
    }

    private var status: String? {
        if companionManager.isRecordingMeeting { return "taking meeting notes. say stop meeting notes when you're done. audio isn't saved." }
        return companionManager.isSilentModeEnabled ? "silent mode is on. replies stay on screen." : nil
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Group {
                if phase == .listening {
                    Text(companionManager.heardText.isEmpty ? "go on" : companionManager.heardText)
                        .lineLimit(2).truncationMode(.head)
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                } else {
                    TextField("", text: $draft, prompt: Text(answering == nil ? "say it, or type it" : "your answer").foregroundStyle(Color(hex: "#A4A4AC")), axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...6)
                        .focused($composing)
                        .onSubmit(sendDraft)
                        .onExitCommand { if answeringID != nil { stopAnswering() } }
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .accessibilityLabel("Type to HeyMate")
                }
            }
            .font(.system(size: 17))
            .foregroundStyle(DS.Colors.paper)
            if phase != .listening {
                Button { isPickingFiles = true } label: {
                    Image(systemName: "paperclip").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color(hex: "#A4A4AC"))
                        .frame(width: 36, height: 38).contentShape(Rectangle())
                }
                .buttonStyle(NotchPressStyle()).pointerCursor().help("Add a file").accessibilityLabel("Add a file")
            }
            action
        }
        .padding(.leading, 22).padding(.trailing, 8).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 27, style: .circular).fill(DS.Colors.paperInk))
        .environment(\.colorScheme, .dark)
        .background {
            Button("Type") { composing = true }.keyboardShortcut("l", modifiers: .command).opacity(0).accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var action: some View {
        if hasDraft, phase != .listening {
            round("arrow.up", label: "Send", action: sendDraft)
        } else if companionManager.isComposerStopVisible, phase != .listening {
            round("stop.fill", label: "Stop") { companionManager.cancelInFlightChatTurn() }
        } else {
            Button(action: talk) {
                NotchMicBars(level: phase == .listening ? companionManager.currentAudioPowerLevel : nil, isStill: isStill)
                    .frame(width: 52, height: 38)
                    .background(Capsule(style: .circular).fill(DS.Colors.atWork))
            }
            .buttonStyle(NotchPressStyle()).pointerCursor()
            .help(phase == .listening ? "That's all" : "Talk to HeyMate")
            .accessibilityLabel(phase == .listening ? "That's all" : "Talk to HeyMate")
        }
    }

    private func round(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .bold)).foregroundStyle(DS.Colors.paperInk)
                .frame(width: 38, height: 38).background(Circle().fill(DS.Colors.atWork))
        }
        .buttonStyle(NotchPressStyle()).pointerCursor().help(label).accessibilityLabel(label)
    }

    private func talk() {
        guard !companionManager.isSilentModeEnabled else {
            composing = true
            notice = "silent mode is on, so type it."
            return
        }
        query = ""
        companionManager.toggleTalkFromNotch()
    }

    private func sendDraft() {
        guard hasDraft else { return }
        if let answering {
            let text = draft
            answer(answering.id, text)
            if answeringID == nil { draft = "" }
            return
        }
        send(MateChatDocuments.messageText(draft, documents: attachments.documents), images: attachments.images)
    }

    private func send(_ text: String, images: [ChatImageAttachment] = []) {
        companionManager.focusMainHeyMateForShortcut()
        notice = nil
        guard companionManager.sendTypedMessage(text, imageAttachments: images) else { return }
        query = ""
        draft = ""
        attachments.clear()
    }

    private func attach(_ urls: [URL]) {
        let other = attachments.add(urls, companionManager: companionManager)
        if !other.isEmpty {
            attachments.problem = companionManager.handFiles(other, toMate: companionManager.mateDirectory.defaultMateID)
            draft = companionManager.currentChat.draftText ?? draft
        }
        composing = true
    }

    // MARK: Sheets and dialogs

    private var sheets: some ViewModifier {
        DayChatSheets(companionManager: companionManager, router: settingsRouter, settingsMate: $settingsMate,
                        settingsSection: $settingsSection, showsFiles: $showsFiles, isPickingFiles: $isPickingFiles,
                        entryPendingDelete: $entryPendingDelete, isConfirmingFreshStart: $isConfirmingFreshStart,
                        draft: $draft, onFiles: attach,
                        onPaste: { composing ? attachments.paste() : false },
                        onAppear: { composing = true },
                        onDisappear: { if answeringID != nil { stopAnswering() } })
    }
}

/// Where the thread is scrolled to.
nonisolated private struct DayScroll: Equatable {
    var content: CGFloat = 0
    var viewport: CGFloat = 0
    /// How far the window's bottom edge is past the end; negative above it.
    var past: CGFloat = 0
}

// MARK: - A moment

private struct DayRow: View, Equatable {
    let entry: DayEntry
    let gutter: CGFloat
    let isNewest: Bool
    let isLast: Bool
    let isFlashing: Bool
    let isOpenChat: Bool
    let isLive: Bool
    let query: String
    let canEdit: Bool
    let canAskAgain: Bool
    let canDelete: Bool
    let namedFiles: [String]
    /// Not observed: the parts that follow it live are their own views.
    let companionManager: CompanionManager
    let onJump: () -> Void
    let onPreview: (URL) -> Void
    let onEdit: () -> Void
    let onAgain: () -> Void
    let onDelete: () -> Void
    @State private var isHovered = false
    @State private var isOpen = false
    @State private var files: [URL] = []

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.entry == b.entry && a.gutter == b.gutter && a.isNewest == b.isNewest && a.isLast == b.isLast && a.isFlashing == b.isFlashing
            && a.isOpenChat == b.isOpenChat && a.isLive == b.isLive && a.query == b.query && a.canEdit == b.canEdit
            && a.canAskAgain == b.canAskAgain && a.canDelete == b.canDelete && a.namedFiles == b.namedFiles
    }

    private var isFinding: Bool { !query.isEmpty }
    private var yours: (body: String, files: [String])? { entry.you.map { DayThread.yourWords($0) } }
    private static let lead: CGFloat = 20

    var body: some View {
        let yours = yours
        VStack(alignment: .leading, spacing: 0) {
            if let yours { you(yours) }
            if let me = entry.me { reply(me, hasQuestion: yours != nil) }
            else if isLive { DayLiveReply(companionManager: companionManager).padding(.top, 6) }
            if isFinding {
                Button(action: onJump) { Text("see it in the day").underline() }
                    .buttonStyle(NotchTalkButtonStyle(kind: .plain))
                    .padding(.leading, -6)
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, gutter + 40).padding(.trailing, 28).padding(.bottom, 32)
        .overlay(alignment: .bottomLeading) { actions.padding(.leading, gutter + 40).padding(.bottom, 5) }
        .background(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if isFlashing {
                    RoundedRectangle(cornerRadius: 14).fill(DS.Colors.needsYou.opacity(0.35))
                        .padding(.leading, gutter + 28).padding(.trailing, 14).padding(.top, -8).padding(.bottom, 10)
                }
                Rectangle().fill(DS.Colors.paperInk.opacity(0.22)).frame(width: 2).padding(.leading, gutter + 15)
                Circle().fill(yours == nil ? DS.Colors.atWork : DS.Colors.paperInk)
                    .overlay { Circle().strokeBorder(DS.Colors.paperInk, lineWidth: 2) }
                    .frame(width: 10, height: 10)
                    .padding(.leading, gutter + 11).padding(.top, Self.lead / 2 - 5)
            }
            .accessibilityHidden(true)
        }
        .overlay(alignment: .topLeading) { time.frame(width: gutter, height: Self.lead, alignment: .trailing) }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .task(id: [entry.me?.id.uuidString ?? ""] + namedFiles) { files = resultFiles() }
        .accessibilityElement(children: .contain)
    }

    private var time: some View {
        HStack(spacing: 4) {
            if entry.you?.spoken == true, gutter >= 90 {
                NotchMicBars(level: nil, isStill: true).scaleEffect(0.75).accessibilityHidden(false).accessibilityLabel("spoken")
            }
            Text(entry.date.formatted(date: .omitted, time: .shortened).lowercased())
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                .foregroundStyle(DS.Colors.paperInkSecondary)
                .lineLimit(1).fixedSize()
        }
    }

    /// You know what you asked, so it is a quiet line to find the answer by.
    @ViewBuilder
    private func you(_ yours: (body: String, files: [String])) -> some View {
        if entry.you?.isDelegatedTask == true {
            Text(entry.you?.taskSource.map { "from \($0)" } ?? "handed over").font(.system(size: 13))
                .foregroundStyle(DS.Colors.paperInkSecondary)
        }
        if !yours.body.isEmpty {
            Text(marked(isFinding ? DayThread.excerpt(yours.body, around: query) : yours.body))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(DS.Colors.paperInkSecondary)
                .lineLimit(isOpen || isFinding ? nil : 2)
                .textSelection(.enabled)
                .frame(minHeight: Self.lead, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if yours.body.count > 160, !isFinding {
                Button(isOpen ? "show less" : "read all of it") { isOpen.toggle() }
                    .buttonStyle(.plain).font(.system(size: 13)).underline()
                    .foregroundStyle(DS.Colors.paperInkSecondary).pointerCursor().padding(.top, 2)
            }
        }
        if !yours.files.isEmpty {
            Label(yours.files.joined(separator: ", "), systemImage: "paperclip")
                .font(.system(size: 13)).foregroundStyle(DS.Colors.paperInkSecondary)
                .lineLimit(2).padding(.top, 3)
        }
    }

    @ViewBuilder
    private func reply(_ me: ChatMessage, hasQuestion: Bool) -> some View {
        if isFinding {
            Text(marked(DayThread.excerpt(NotchWords.readable(me.visibleText), around: query)))
                .font(.system(size: 17)).lineSpacing(4).foregroundStyle(DayChatView.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, hasQuestion ? 5 : 0)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                DayRecaps(entry: entry, isLatest: isLast, companionManager: companionManager)
                DayReply(text: words(of: me), isNewest: isNewest || isLast)
                    .chatReplyCopyMenu(me.visibleText)
                ForEach(files, id: \.self) { file in DayFileCard(file: file) { onPreview(file) } }
                if me.hasSavedVisualAnswer, isOpenChat { DayReplay(messageID: me.id, companionManager: companionManager) }
                if me.activeDocument != nil {
                    ActiveDocumentReceipt(coverage: me.activeDocument, companionManager: companionManager, asTalk: false).modifier(DayDarkSheet())
                }
                if me.routineIDs?.isEmpty == false {
                    RoutineReceiptRows(ids: me.routineIDs, companionManager: companionManager).modifier(DayDarkSheet())
                }
                if isLast, isOpenChat { DayNextSteps(me: me, companionManager: companionManager) }
            }
            .padding(.top, hasQuestion ? 5 : 0)
        }
    }

    private var actions: some View {
        HStack(spacing: 2) {
            if let me = entry.me { tool("doc.on.doc", "Copy the answer") { ChatReplyClipboard.copy(ChatReplyText.readableMarkdown(me.visibleText)) } }
            if canEdit { tool("pencil", "Say it differently", action: onEdit) }
            if canAskAgain { tool("arrow.clockwise", "Answer again", action: onAgain) }
            if canDelete { tool("trash", "Delete this", action: onDelete) }
        }
        .padding(.leading, -7)
        .opacity(isHovered && !isFinding ? 1 : 0)
        .allowsHitTesting(isHovered && !isFinding)
    }

    private func tool(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.Colors.paperInkSecondary)
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(NotchPressStyle()).pointerCursor().help(label).accessibilityLabel(label)
    }

    /// The answer without the blocks an agent adds for the app to read.
    private func words(of me: ChatMessage) -> String {
        let spoken = AgentReplyBlocks.extract(from: me.visibleText).spokenText
        return spoken.isEmpty ? me.visibleText : spoken
    }

    /// Files this answer made that are still where it left them.
    private func resultFiles() -> [URL] {
        guard let me = entry.me else { return [] }
        let run = me.taskRunID.flatMap { id in companionManager.agentRuns.first { $0.id == id } }
        let named = namedFiles
            + AgentReplyBlocks.extract(from: me.visibleText).presentedArtifacts
        var seen = Set<URL>()
        return ((run.map { AgentWorkResults.artifactURLs(in: $0) } ?? [])
            + named.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).standardizedFileURL })
            .filter { seen.insert($0).inserted && AgentWorkResults.verifiedFile($0) }.prefix(4).map { $0 }
    }

    private func marked(_ text: String) -> AttributedString {
        var marked = AttributedString(text)
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return marked }
        var from = marked.startIndex
        while let found = marked[from...].range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) {
            marked[found].backgroundColor = DS.Colors.needsYou
            from = found.upperBound
        }
        return marked
    }
}

/// The reply as it arrives.
private struct DayLiveReply: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !companionManager.streamingAssistantText.isEmpty { DayReply(text: companionManager.streamingAssistantText, isNewest: true) }
            if let reel = companionManager.streamingAssistantReel { DayDrawing(reel: reel) }
        }
    }
}

/// Browser work that led to an answer.
private struct DayRecaps: View {
    let entry: DayEntry
    let isLatest: Bool
    let companionManager: CompanionManager
    @ObservedObject private var browserRuns = ChatBrowserRuns.shared

    var body: some View {
        if let asked = entry.you?.createdAt, let answered = entry.me?.createdAt {
            ForEach(browserRuns.runs(forChat: entry.chatID).filter { !$0.isLive && $0.startedAt >= asked && $0.startedAt <= answered }) {
                DayBrowserCard(run: $0, isLatest: isLatest, companionManager: companionManager)
            }
        }
    }
}

private struct DayReplay: View {
    let messageID: UUID
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        HStack(spacing: 10) {
            Button("play it again") { companionManager.replayChatDrawing(messageID: messageID) }
                .buttonStyle(NotchTalkButtonStyle(kind: .ink))
            Button("look closer") { companionManager.replayChatDrawing(messageID: messageID, inspect: true) }
                .buttonStyle(NotchTalkButtonStyle(kind: .outline))
        }
        .disabled(companionManager.isComposerStopVisible)
    }
}

/// What to ask next, under the latest answer.
private struct DayNextSteps: View {
    let me: ChatMessage
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        if !companionManager.isComposerStopVisible {
            if ReplyFollowUps.isEnabled, !companionManager.areReplyFollowUpsPaused,
               !companionManager.dismissedReplyFollowUps.contains(me.id), !me.followUpActions.isEmpty {
                WrappingRowLayout(spacing: 10) {
                    ForEach(Array(me.followUpActions.prefix(3).enumerated()), id: \.offset) { index, action in
                        Button(action.label) { companionManager.selectReplyFollowUp(action, messageID: me.id, asTalk: false) }
                            .buttonStyle(NotchTalkButtonStyle(kind: index == 0 ? .ink : .outline)).help(action.request)
                    }
                }
                .onAppear { companionManager.noteReplyFollowUpsPresented(me.id) }
            } else if let next = companionManager.harnessReplyChrome[me.id]?.nextActions, !next.isEmpty {
                WrappingRowLayout(spacing: 10) {
                    ForEach(next.prefix(3), id: \.self) { action in
                        Button(action) { _ = companionManager.sendTypedMessage(action) }.buttonStyle(NotchTalkButtonStyle(kind: .outline))
                    }
                }
            }
        }
    }
}

/// The answer: the biggest thing in the thread. A short one is said big, a
/// long one is set to be read.
private struct DayReply: View {
    let text: String
    var isNewest = false

    var body: some View {
        let answer = DayThread.answer(text)
        if answer.drawings.isEmpty {
            words(text)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if !answer.words.isEmpty { words(answer.words) }
                ForEach(Array(answer.drawings.enumerated()), id: \.offset) { DayDrawing(reel: $0.element) }
            }
        }
    }

    @ViewBuilder
    private func words(_ text: String) -> some View {
        if DayThread.needsDarkSheet(text) {
            ChatMarkdownText(text: text).modifier(DayDarkSheet())
        } else {
            let size = DayThread.answerSize(text, isNewest: isNewest)
            ChatMarkdownText(text: text)
                .environment(\.chatReadingFont, size > 18 ? .system(size: size, weight: .semibold, design: .rounded) : .system(size: size))
                .environment(\.dsInk, .paper)
                .lineSpacing(size > 18 ? 2 : 5)
                .textSelection(.enabled)
        }
    }
}

/// The drawing under an answer. It starts as a strip, because a full one is
/// taller than the page and would push the answer out of sight.
private struct DayDrawing: View {
    let reel: ChatReel
    @Environment(\.dayOpensDrawings) private var openDrawings
    @State private var isOpen = false

    var body: some View {
        if isOpen {
            VStack(alignment: .leading, spacing: 8) {
                ChatReelView(reel: reel).modifier(DayDarkSheet())
                Button("show it small") { isOpen = false }
                    .buttonStyle(.plain).font(.system(size: 13)).underline()
                    .foregroundStyle(DS.Colors.paperInkSecondary).pointerCursor()
            }
        } else {
            NotchReelStrip(reel: reel, onPaper: true) {
                if let openDrawings { openDrawings() } else { isOpen = true }
            }
        }
    }
}

private extension EnvironmentValues {
    /// Set where there is no room for a full drawing: opens the big chat instead.
    @Entry var dayOpensDrawings: (() -> Void)?
}

/// Paper reads in ink, whatever surface it lies on.
private struct OnPaper: ViewModifier {
    func body(content: Content) -> some View {
        content
            .foregroundStyle(DS.Colors.paperInk)
            .environment(\.dsInk, .paper)
            .environment(\.colorScheme, .light)
    }
}

/// AI usage in full on its paper card: rings, limits, resets, live sessions.
struct NotchUsageCard: View {
    let companionManager: CompanionManager

    var body: some View {
        NotchUsageView(companionManager: companionManager, floating: true, onPaper: true)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background { PaperSurface(cornerRadius: 22) }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.colorScheme, .light)
            .accessibilityIdentifier("notch-home-usage-card")
    }
}

/// Drawings, tables and older cards are made for the dark chat.
private struct DayDarkSheet: ViewModifier {
    func body(content: Content) -> some View {
        content
            .environment(\.dsInk, .dark)
            .environment(\.colorScheme, .dark)
            .foregroundStyle(DS.Colors.textPrimary)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(DS.Colors.paperInk))
    }
}

private struct DayBrowserCard: View {
    let run: ChatBrowserRun
    let isLatest: Bool
    let companionManager: CompanionManager

    var body: some View {
        ChatBrowserRunCard(
            run: run, isLatest: isLatest,
            onStop: { companionManager.cancelInFlightChatTurn() },
            onTakeOver: { BrowserBridge.shared.takeOver(run: run) },
            onReply: { _ = companionManager.sendTypedMessage($0) },
            needsExtensionReload: BrowserBridge.shared.extensionSendsNoPictures,
            onOpenExtensions: { BrowserBridge.shared.openSetup() })
            .environment(\.colorScheme, .dark)
            .environment(\.dsInk, .dark)
    }
}

private struct DayFileCard: View {
    let file: URL
    let onOpen: () -> Void

    private var kind: String {
        let type = file.pathExtension.lowercased()
        if type.isEmpty { return "open it" }
        return ["md", "markdown", "txt", "rtf", "doc", "docx", "pages"].contains(type) ? "open the doc" : "open the \(type)"
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Rectangle().fill(DS.Colors.paperInk).frame(width: 15, height: 4)
                    ForEach(0..<2, id: \.self) { _ in Rectangle().fill(Color(hex: "#8A877E")).frame(height: 2) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6).padding(.vertical, 8)
                .frame(width: 38, height: 48)
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(DS.Colors.paperInk, lineWidth: 2) }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.deletingPathExtension().lastPathComponent)
                        .font(.system(size: 18, weight: .bold, design: .rounded)).lineLimit(1).truncationMode(.middle)
                    Text(kind)
                        .font(.system(size: 14)).foregroundStyle(DS.Colors.paperInkSecondary)
                }
            }
            .foregroundStyle(DS.Colors.paperInk)
            .padding(.leading, 12).padding(.trailing, 20).padding(.vertical, 11)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white)
                    .shadow(color: Color(hex: "#463719").opacity(0.18), radius: 8, y: 5)
            }
        }
        .buttonStyle(NotchPressStyle())
        .pointerCursor()
        .modifier(DayLean(-0.6))
    }
}

/// A sheet laid down by hand. Straight with Reduce Motion.
private struct DayLean: ViewModifier {
    let degrees: Double
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    init(_ degrees: Double) { self.degrees = degrees }
    func body(content: Content) -> some View { content.rotationEffect(.degrees(reducesMotion ? 0 : degrees)) }
}

private struct DayRailRow: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(DS.Fonts.bodyLarge)
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: DS.CornerRadius.medium, style: .continuous)
                    .fill(isSelected ? DS.Colors.surface3 : isHovered ? DS.Colors.surface1 : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointerCursor()
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Asides

/// Things HeyMate asks once in a while, above the message box.
private struct DayPrompts: View {
    @ObservedObject var companionManager: CompanionManager
    let onFreshStart: () -> Void

    var body: some View {
        let chat = companionManager.currentChat.id
        TalkConfirmation(companionManager: companionManager).frame(maxWidth: 620)
        if companionManager.draftRevisionForChat != nil {
            DraftRevisionReceipt(companionManager: companionManager).modifier(DayDarkSheet()).frame(maxWidth: 620)
        }
        if companionManager.mateAgentRecoveredWorkChatIDs.contains(chat) {
            line("something I started earlier is still running. stop it before starting another job.", yes: "stop it") {
                companionManager.stopRecoveredMateAgentWork(chatID: chat)
            }
        } else if companionManager.mateAgentRecoveryBlockedChatIDs.contains(chat) {
            line("I can't tell how the last job ended. nothing was run again.", yes: "start fresh", onYes: onFreshStart)
        } else if companionManager.isSilentModeSuggestionVisible {
            line("I just answered out loud through your speakers. type and read instead?", yes: "go silent", no: "keep talking",
                 onNo: companionManager.dismissSilentModeSuggestion, onYes: companionManager.acceptSilentModeSuggestion)
        } else if companionManager.isAnalyticsConsentNudgeVisible {
            line("help improve HeyMate? share usage counts, linked by a random install ID. never your messages, screenshots, or files. you can turn it off any time in Privacy & Data.",
                 yes: "share usage counts", no: "no thanks",
                 onNo: companionManager.dismissAnalyticsConsentNudge, onYes: companionManager.acceptAnalyticsConsentNudge)
        } else if companionManager.isStarNudgeVisible {
            line("enjoying HeyMate? it's free and open source, and a star on GitHub helps other people find it.",
                 yes: "star on GitHub", no: "not now",
                 onNo: companionManager.dismissStarNudge, onYes: companionManager.acceptStarNudge)
        }
    }

    private func line(_ text: String, yes: String, no: String? = nil, onNo: @escaping () -> Void = {}, onYes: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text).font(.system(size: 14)).foregroundStyle(DayChatView.secondaryInk).fixedSize(horizontal: false, vertical: true)
            if let no { Button(no, action: onNo).buttonStyle(NotchTalkButtonStyle(kind: .plain)) }
            Button(yes, action: onYes).buttonStyle(NotchTalkButtonStyle(kind: .outline))
        }
        .padding(.leading, 28)
    }
}

// MARK: - Plumbing

/// Images and documents waiting to go with the next message.
@MainActor
final class DayAttachments: ObservableObject {
    @Published private(set) var images: [ChatImageAttachment] = []
    @Published private(set) var documents: [MateChatDocument] = []
    @Published var problem: String?

    var isEmpty: Bool { images.isEmpty && documents.isEmpty }

    /// Takes what a message can carry and returns the rest (folders, apps).
    func add(_ urls: [URL], companionManager: CompanionManager) -> [URL] {
        problem = nil
        let picked = MateChatDocuments.classify(urls)
        addImages(picked.images)
        if !picked.documents.isEmpty { addDocuments(picked.documents, companionManager: companionManager) }
        return picked.other
    }

    private func addImages(_ urls: [URL]) {
        for url in urls {
            guard images.count < ChatImageAttachment.maximumCount else {
                problem = "up to \(ChatImageAttachment.maximumCount) images at a time."
                return
            }
            do { images.append(try ChatImageAttachment.load(from: url)) } catch { problem = error.localizedDescription }
        }
    }

    /// Copied into HeyMate's inbox now, named to it when the message goes.
    private func addDocuments(_ urls: [URL], companionManager: CompanionManager) {
        let mateID = companionManager.mateDirectory.defaultMateID
        companionManager.ensureMateFolder(id: mateID)
        guard let path = companionManager.mates.first(where: { $0.id == mateID })?.folderPath else {
            problem = "HeyMate has no folder to put files in."
            return
        }
        let room = max(0, MateChatDocuments.maximumCount - documents.count)
        let result = MateChatDocuments.attach(Array(urls.prefix(room)), into: URL(fileURLWithPath: path, isDirectory: true))
        documents += result.documents
        problem = result.problems.first ?? (urls.count > room ? "up to \(MateChatDocuments.maximumCount) files at a time." : nil)
    }

    /// The text field only pastes text, so an image on the clipboard is
    /// attached instead. False leaves the paste to the field.
    func paste() -> Bool {
        guard let content = ChatImagePaste.content(of: .general) else { return false }
        problem = nil
        switch content {
        case .files(let urls): addImages(urls)
        case .imageData(let data):
            guard images.count < ChatImageAttachment.maximumCount else {
                problem = "up to \(ChatImageAttachment.maximumCount) images at a time."
                return true
            }
            do { images.append(try ChatImageAttachment.make(from: data, fileName: "Pasted image")) } catch { problem = error.localizedDescription }
        }
        return true
    }

    func removeImage(_ id: UUID) { images.removeAll { $0.id == id }; problem = nil }
    func removeDocument(_ id: UUID) { documents.removeAll { $0.id == id }; problem = nil }
    func clear() { images = []; documents = []; problem = nil }
}

private struct DayChatSync: ViewModifier {
    @ObservedObject var companionManager: CompanionManager
    let onThreadChanged: () -> Void
    let onOpenChatChanged: () -> Void
    let onDraftChanged: (String) -> Void
    let onFocusRequested: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: companionManager.savedChats) { _, _ in onThreadChanged() }
            .onChange(of: companionManager.currentChat.messages) { _, _ in onThreadChanged() }
            .onChange(of: companionManager.currentChat.id, initial: true) { _, _ in onOpenChatChanged() }
            .onChange(of: companionManager.currentChat.draftText) { _, draft in if let draft { onDraftChanged(draft) } }
            .onChange(of: companionManager.focusedMateResultMessageID, initial: true) { _, id in if id != nil { onFocusRequested() } }
            .onChange(of: companionManager.focusedTaskRunID, initial: true) { _, id in if id != nil { onFocusRequested() } }
            // "today" is yesterday after midnight.
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in onThreadChanged() }
    }
}

private struct DayChatSheets: ViewModifier {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var router: MateSettingsRouter
    @Binding var settingsMate: Mate?
    @Binding var settingsSection: MateSettingsSection
    @Binding var showsFiles: Bool
    @Binding var isPickingFiles: Bool
    @Binding var entryPendingDelete: DayEntry?
    @Binding var isConfirmingFreshStart: Bool
    @Binding var draft: String
    let onFiles: ([URL]) -> Void
    let onPaste: () -> Bool
    let onAppear: () -> Void
    let onDisappear: () -> Void
    @State private var pasteMonitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                onAppear()
                guard pasteMonitor == nil else { return }
                pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                          event.charactersIgnoringModifiers?.lowercased() == "v", event.window?.isKeyWindow == true else { return event }
                    return onPaste() ? nil : event
                }
            }
            .onDisappear {
                if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
                pasteMonitor = nil
                onDisappear()
            }
            .onChange(of: draft) { _, text in companionManager.updateCurrentDraft(text) }
            .onReceive(router.$pending) { request in
                guard request != nil, let request = router.take(),
                      let mate = companionManager.mates.first(where: { $0.id == request.mateID }) else { return }
                settingsSection = request.section
                settingsMate = mate
            }
            .onReceive(router.$filesMateID) { id in
                guard id != nil, router.takeFiles() != nil else { return }
                Task { @MainActor in
                    // Let the settings sheet finish closing first.
                    try? await Task.sleep(for: .milliseconds(350))
                    showsFiles = true
                }
            }
            .onChange(of: companionManager.requestedMateAttention, initial: true) { _, item in
                guard let item else { return }
                companionManager.requestedMateAttention = nil
                // Anything waiting is already beside the thread.
                guard item.kind == .routineStopped, item.targetID == nil else { return }
                settingsSection = .proactive
                settingsMate = companionManager.mates.first { $0.id == item.mateID }
            }
            .sheet(item: $settingsMate) { mate in
                MateSettingsSheet(
                    mate: mate, companionManager: companionManager, initialSection: settingsSection,
                    onOpenSection: { companionManager.openDesktopWindow(section: $0) },
                    onSave: { name, job, soul, face in
                        companionManager.updateMateProfile(id: mate.id, name: name, job: job, soul: soul, faceAssetName: face)
                    },
                    onDelete: { companionManager.deleteMate(id: mate.id) })
                    .preferredColorScheme(.dark)
            }
            .sheet(isPresented: $showsFiles) {
                if let mate = companionManager.heyMate, let folder = mate.folderPath {
                    MateFilesView(folderPath: folder, mateName: mate.name, onAsk: { path in
                        showsFiles = false
                        let file = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(path).path
                        draft = (draft.isEmpty ? "" : draft + "\n") + "About \(file): "
                    }, onClose: { showsFiles = false })
                        .preferredColorScheme(.dark)
                }
            }
            .fileImporter(isPresented: $isPickingFiles, allowedContentTypes: [.image, .pdf, .text, .sourceCode, .rtf, .commaSeparatedText, .data],
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { onFiles(urls) }
            }
            .confirmationDialog("Delete this from your day?", isPresented: Binding(get: { entryPendingDelete != nil }, set: { if !$0 { entryPendingDelete = nil } }),
                                titleVisibility: .visible, presenting: entryPendingDelete) { entry in
                Button("Delete", role: .destructive) { companionManager.deleteThreadMessages(Set(entry.messageIDs), chatID: entry.chatID) }
                Button("Cancel", role: .cancel) {}
            } message: { entry in
                Text(entry.you != nil && entry.me != nil ? "What you said and HeyMate's answer are removed. This can't be undone." : "This can't be undone.")
            }
            .confirmationDialog("Start a new HeyMate Agent conversation?", isPresented: $isConfirmingFreshStart, titleVisibility: .visible) {
                Button("Start fresh", role: .destructive) {
                    companionManager.startNewMateAgentConversationAfterUnverifiedRecovery(chatID: companionManager.currentChat.id)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("How the earlier job ended is unknown, and things it did outside HeyMate may not have stopped. Your messages and files stay. Nothing is run again; check the earlier work before asking for it again.")
            }
    }
}

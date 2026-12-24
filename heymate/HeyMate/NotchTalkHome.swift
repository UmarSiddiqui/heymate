//
//  NotchTalkHome.swift
//  HeyMate
//
//  The open notch, all of it: HeyMate's face and answer, the chat, today's
//  ideas and AI usage take turns in one black panel, each a labelled tab,
//  with the message box always under them. Jobs and questions that are not
//  what you are talking about hang beside it as small notes.
//

import Combine
import SwiftUI

nonisolated enum NotchTalkLayout {
    static let panelWidth: CGFloat = 640
    static let noteWidth: CGFloat = 228
    static let noteGap: CGFloat = 20
    /// Room around the panel for its shadow and the notes' tilt.
    static let shadowRoom: CGFloat = 28
    static let bottomRadius: CGFloat = 42
    static var widthWithNotes: CGFloat { panelWidth + 2 * (noteGap + noteWidth + shadowRoom) }
    static var widthAlone: CGFloat { panelWidth + 2 * shadowRoom }

    /// Notes hang beside the panel when the screen has room, under it when not.
    static func notesFitBeside(screenWidth: CGFloat) -> Bool {
        screenWidth - 2 * NotchHomeLayout.gap >= widthWithNotes
    }

    /// The black panel inside its window, in the same coordinates.
    static func panelFrame(in window: CGRect) -> CGRect {
        CGRect(x: window.midX - panelWidth / 2, y: window.minY + shadowRoom,
               width: panelWidth, height: max(0, window.height - shadowRoom))
    }

    /// The window for content of `height`, hung from `top` and centred on the notch.
    static func frame(notchMidX: CGFloat, top: CGFloat, visible: CGRect, height: CGFloat, besideNotes: Bool) -> CGRect {
        let width = min(besideNotes ? widthWithNotes : widthAlone, visible.width - 2 * NotchHomeLayout.gap)
        let fitted = max(1, min(height, top - visible.minY - NotchHomeLayout.gap))
        let left = max(visible.minX + NotchHomeLayout.gap,
                       min(notchMidX - width / 2, visible.maxX - NotchHomeLayout.gap - width))
        return CGRect(x: left, y: top - fitted, width: width, height: fitted)
    }
}

/// Finished jobs the person has already looked at in the notch. Lives for
/// this launch: a note is news, and the chat keeps the record.
@MainActor
enum NotchSeenRuns {
    static let launchedAt = Date()
    static var ids: Set<UUID> = []

    static func isNews(_ run: AgentRun, now: Date = Date()) -> Bool {
        guard run.status == .succeeded || run.status == .failed, !ids.contains(run.id),
              let finished = run.finishedAt else { return false }
        return finished > launchedAt && now.timeIntervalSince(finished) < 60 * 60
    }
}

/// Which page the open notch is on. The controller sets it from outside.
@MainActor
final class NotchHomeState: ObservableObject {
    enum Page: String, CaseIterable { case talk, chat, ideas, usage, mates }
    @Published var page: Page = .talk
}

/// How one page of the open notch becomes the next. The panel's height, the
/// tab pill and the sheet of paper ride one spring, so they move as one body;
/// the words only fade, out fast and then in, while the paper changes shape.
nonisolated enum NotchMorph {
    static let body = Animation.spring(response: 0.4, dampingFraction: 0.82)
    static let leave = Animation.easeOut(duration: 0.12)
    static let arrive = Animation.easeOut(duration: 0.22).delay(0.09)
    /// A page waits this far to the side its tab is on.
    static let drift: CGFloat = 26

    static func offset(of page: NotchHomeState.Page, from shown: NotchHomeState.Page) -> CGFloat {
        let all = NotchHomeState.Page.allCases
        guard let own = all.firstIndex(of: page), let current = all.firstIndex(of: shown) else { return 0 }
        return own == current ? 0 : own > current ? drift : -drift
    }
}

/// The paper behind every page but talk. At 0 it is a disc hidden behind the
/// face, at 1 the full sheet, so paper grows out of the face and back into it.
nonisolated struct NotchSheetShape: Shape {
    var amount: CGFloat
    static let sideGap: CGFloat = 12
    static let topGap: CGFloat = 10
    static let radius: CGFloat = 22
    static let faceTop: CGFloat = 12
    static let faceSize: CGFloat = 104

    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func sheet(in rect: CGRect) -> CGRect {
        let full = CGRect(x: rect.minX + Self.sideGap, y: rect.minY + Self.topGap,
                          width: max(0, rect.width - 2 * Self.sideGap), height: max(0, rect.height - Self.topGap))
        let side = Self.faceSize * 0.76
        let disc = CGRect(x: rect.midX - side / 2, y: rect.minY + Self.faceTop + (Self.faceSize - side) / 2, width: side, height: side)
        func mix(_ from: CGFloat, _ to: CGFloat) -> CGFloat { from + (to - from) * amount }
        return CGRect(x: mix(disc.minX, full.minX), y: mix(disc.minY, full.minY),
                      width: max(0, mix(disc.width, full.width)), height: max(0, mix(disc.height, full.height)))
    }

    func path(in rect: CGRect) -> Path {
        let sheet = sheet(in: rect)
        let round = Self.faceSize * 0.38
        let radius = max(0, min(round + (Self.radius - round) * amount, sheet.width / 2, sheet.height / 2))
        return Path(roundedRect: sheet, cornerRadius: radius, style: .continuous)
    }
}

struct NotchTalkHome: View {
    typealias Page = NotchHomeState.Page
    enum Focus: Equatable { case talk, ask(UUID), run(UUID) }

    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var connectors: ConnectorToolCoordinator
    @ObservedObject var inbox: MateInboxStore = .shared
    @ObservedObject var state: NotchHomeState
    @ObservedObject private var usage = NotchUsageStore.shared
    /// Height of the strip the hardware notch covers. Zero when floating.
    let topInset: CGFloat
    var notesBeside = true
    var maximumHeight: CGFloat = 800
    /// Opened because something needs a decision, so show that first.
    var startsOnAsk = false
    var onClose: () -> Void = {}
    var onPointerInside: (Bool) -> Void = { _ in }
    var onContentHeight: (CGFloat) -> Void = { _ in }
    var onSpreadIdeas: () -> Void = {}

    @AppStorage(NotchUsageStore.reduceMotionKey) private var reducesNotchMotion = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var focus: Focus = .talk
    @State private var draft = ""
    @State private var notice: String?
    @State private var showsAbout = false
    @State private var hovering: Set<String> = []
    /// The page on screen. It follows `state.page` once that page is laid out.
    @State private var shown: Page
    /// Pages kept laid out, so going back to one costs nothing.
    @State private var mounted: Set<Page>
    @Namespace private var tabs
    @FocusState private var composing: Bool

    init(companionManager: CompanionManager, inbox: MateInboxStore = .shared, state: NotchHomeState? = nil, topInset: CGFloat,
         notesBeside: Bool = true, maximumHeight: CGFloat = 800, startsOnAsk: Bool = false,
         onClose: @escaping () -> Void = {}, onPointerInside: @escaping (Bool) -> Void = { _ in },
         onContentHeight: @escaping (CGFloat) -> Void = { _ in },
         onSpreadIdeas: @escaping () -> Void = {}) {
        self.companionManager = companionManager
        connectors = companionManager.connectorToolCoordinator
        self.inbox = inbox
        let state = state ?? NotchHomeState()
        self.state = state
        _shown = State(initialValue: state.page)
        _mounted = State(initialValue: [state.page])
        self.topInset = topInset
        self.notesBeside = notesBeside
        self.maximumHeight = maximumHeight
        self.startsOnAsk = startsOnAsk
        self.onClose = onClose
        self.onPointerInside = onPointerInside
        self.onContentHeight = onContentHeight
        self.onSpreadIdeas = onSpreadIdeas
    }

    // MARK: What is going on

    private var session: ChatSession { companionManager.heyMateTalkSession }
    private var runs: [AgentRun] { companionManager.agentRuns }
    private var asks: [NotchAsk] { NotchAsk.all(runs: runs, inbox: inbox.pendingItems) }
    private var phase: NotchWords.Phase {
        NotchWords.phase(companionManager.state, streaming: companionManager.streamingAssistantText)
    }
    private var exchange: NotchExchange? { NotchExchange.latest(in: session.messages, now: Date()) }

    private var focusedAsk: NotchAsk? {
        guard case .ask(let id) = focus else { return nil }
        return asks.first { $0.id == id }
    }

    private var focusedRun: AgentRun? {
        guard case .run(let id) = focus else { return nil }
        return runs.first { $0.id == id }
    }

    /// The job this answer started or reported on, shown under the answer.
    private var attachedRun: AgentRun? {
        guard phase == .resting || phase == .answering, let run = exchange?.run(in: runs, chatID: session.id) else { return nil }
        switch run.status {
        case .succeeded: return AgentWorkResults.artifactURLs(in: run).isEmpty ? nil : run
        case .failed, .cancelled: return nil
        default: return run
        }
    }

    /// Everything already on the panel, so no note repeats it.
    private var shownIDs: Set<UUID> {
        if connectors.pendingRequest != nil { return [] }
        if let ask = focusedAsk { return [ask.id] }
        if let run = focusedRun { return [run.id] }
        return Set([attachedRun?.id, exchange?.answer?.taskRunID].compactMap { $0 })
    }

    private var waitingNotes: [NotchAsk] { Array(asks.filter { !shownIDs.contains($0.id) }.prefix(2)) }
    private var jobNotes: [AgentRun] {
        Array(runs.filter { run in
            guard !shownIDs.contains(run.id), !run.status.needsUser else { return false }
            return !run.status.isTerminal || NotchSeenRuns.isNews(run)
        }.sorted { $0.createdAt > $1.createdAt }.prefix(2))
    }

    private var reducedMotion: Bool { reducesMotion || reducesNotchMotion }
    private func motion(_ animation: Animation) -> Animation? { reducedMotion ? nil : animation }

    // MARK: Body

    var body: some View {
        Group {
            if notesBeside {
                panel.background(alignment: .top) { sideNotes }
            } else {
                VStack(spacing: 14) {
                    panel
                    HStack(alignment: .top, spacing: 14) { ForEach(waitingNotes) { askNote($0, tilt: 0) }; ForEach(jobNotes) { jobNote($0, tilt: 0) } }
                }
            }
        }
        .padding(.bottom, NotchTalkLayout.shadowRoom)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { onContentHeight(proxy.size.height) }
                    .onChange(of: proxy.size.height) { _, height in onContentHeight(height) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.companionMotionSuppressed, reducesNotchMotion)
        .onAppear {
            composing = true
            if startsOnAsk, let ask = asks.last { focus = .ask(ask.id); state.page = .talk }
            companionManager.notchAnswerID = nil
        }
        .onDisappear {
            markSeen()
            companionManager.notchAnswerID = nil
        }
        .onChange(of: companionManager.shouldRevealAgentsTab) { _, reveal in
            guard reveal else { return }
            companionManager.shouldRevealAgentsTab = false
            state.page = .talk
            if let ask = asks.last, attachedRun?.id != ask.id { focus = .ask(ask.id) }
        }
        .onChange(of: focusedAsk?.takesWords == true ? focusedAsk?.id : nil) { _, id in companionManager.notchAnswerID = id }
        .onChange(of: focus) { _, _ in markSeen(); notice = nil }
        .onChange(of: state.page) { _, page in
            if mounted.contains(page) { reveal() } else { mounted.insert(page) }
        }
        .onChange(of: connectors.pendingRequest != nil) { _, waits in if waits { state.page = .talk } }
        .onChange(of: companionManager.matesEnabled) { _, on in if !on, state.page == .mates { state.page = .talk } }
        .onChange(of: companionManager.commandBarFeedback) { _, text in notice = text }
        .onChange(of: phase) { _, phase in
            if phase == .listening || phase == .thinking {
                notice = nil
                if focusedAsk?.takesWords != true { focus = .talk }
                if state.page != .chat { state.page = .talk }
            }
            // A page nobody sees should not redraw with every word.
            if phase != .resting { mounted.formIntersection([shown, state.page]) }
        }
        .accessibilityIdentifier("notch-talk-home")
    }

    /// Morphs to the page asked for. A page that was just added first gets a
    /// moment to lay itself out, so that work never eats the first frames.
    private func reveal(afterLayout: Bool = false) {
        guard !afterLayout else {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(20))
                reveal()
            }
            return
        }
        guard shown != state.page, mounted.contains(state.page) else { return }
        withAnimation(motion(NotchMorph.body)) {
            shown = state.page
            notice = nil
        }
    }

    private func markSeen() {
        for run in [attachedRun, focusedRun].compactMap({ $0 }) where run.status.isTerminal { NotchSeenRuns.ids.insert(run.id) }
        if let id = exchange?.answer?.taskRunID { NotchSeenRuns.ids.insert(id) }
    }

    private func track(_ part: String, _ inside: Bool) {
        if inside { hovering.insert(part) } else { hovering.remove(part) }
        onPointerInside(!hovering.isEmpty)
    }

    // MARK: Panel

    private var panel: some View {
        VStack(spacing: 0) {
            bar.padding(.horizontal, 14)
            pageView
            if let notice {
                Text(notice)
                    .font(.system(size: 13))
                    .foregroundStyle(DS.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14).padding(.horizontal, 38)
            }
            TalkConfirmation(companionManager: companionManager).padding(.top, 14).padding(.horizontal, 38)
            composer
                .padding(.top, shown == .talk ? 18 : 6)
                .padding(.leading, 30).padding(.trailing, 20)
        }
        .padding(.top, max(topInset, 8) + 8)
        .padding(.bottom, 18)
        .frame(width: NotchTalkLayout.panelWidth)
        .background { surface }
        .clipShape(shape)
        .contentShape(shape)
        .onHover { track("panel", $0) }
        .animation(motion(.spring(response: 0.38, dampingFraction: 0.86)), value: focus)
        .animation(motion(.easeOut(duration: 0.2)), value: phase)
        .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
    }

    // MARK: Pages

    private var pages: [Page] { Page.allCases.filter { $0 != .mates || companionManager.matesEnabled } }

    /// Every page by name on the left; the bigger app, the cursor buddy and
    /// Settings on the right. Nothing is folded into a menu.
    private var bar: some View {
        HStack(spacing: 2) {
            HStack(spacing: 2) {
                ForEach(Array(pages.enumerated()), id: \.element) { index, page in
                    Button { state.page = page } label: { tabLabel(page, DS.Colors.textPrimary.opacity(0.86)) }
                        .buttonStyle(NotchPageTabStyle(isCurrent: page == shown))
                        // The system's square ring sat on the first tab whenever the
                        // notch opened. Only the button itself can turn it off.
                        .focusEffectDisabled()
                        .matchedGeometryEffect(id: page, in: tabs)
                        // Only the chat takes long enough to lay out to be worth a head
                        // start. Ideas may start a check-in, so it waits for the click.
                        .onHover { if $0, page == .chat { mounted.insert(page) } }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                        .help(tabHelp(page))
                        .accessibilityAddTraits(page == state.page ? .isSelected : [])
                        .accessibilityIdentifier("notch-page-\(page.rawValue)")
                }
            }
            // One pill for all tabs, so it slides instead of blinking across,
            // and the names turn dark exactly where it covers them.
            .overlay {
                ZStack {
                    pill
                    HStack(spacing: 2) { ForEach(pages, id: \.self) { tabLabel($0, DS.Colors.paperInk) } }
                        .mask { pill }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            Spacer(minLength: 8)
            NotchCursorDock(companionManager: companionManager, homePill: true)
                .accessibilityIdentifier("notch-home-cursor-dock")
            icon("arrow.up.left.and.arrow.down.right", "Open the big chat") { openThread() }
                .accessibilityIdentifier("notch-home-open-app")
            icon("gearshape", "Settings") { companionManager.openDesktopWindow(section: .settings) }
                .keyboardShortcut(",", modifiers: .command)
            icon("info.circle", "About, updates and quit") { showsAbout.toggle() }
                .popover(isPresented: $showsAbout, arrowEdge: .bottom) {
                    NotchAboutContent(onQuit: { showsAbout = false })
                        .onAppear { companionManager.setNotchAboutPopoverPresented(true) }
                        .onDisappear { companionManager.setNotchAboutPopoverPresented(false) }
                }
        }
    }

    private var pill: some View {
        Capsule(style: .circular).fill(DS.Colors.paper)
            .matchedGeometryEffect(id: shown, in: tabs, isSource: false)
    }

    private func tabLabel(_ page: Page, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Text(page.rawValue)
            if let count = figure(page) { Text(count).monospacedDigit().opacity(0.62) }
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(color)
        .lineLimit(1).fixedSize()
        // A fifth tab must not squeeze the buddy button's name.
        .padding(.horizontal, pages.count > 4 ? 9 : 13).frame(height: 32)
    }

    private func figure(_ page: Page) -> String? {
        switch page {
        case .ideas: return ideaCount > 0 ? "\(ideaCount)" : nil
        case .usage: return usage.tightestHeadline
        case .talk, .chat, .mates: return nil
        }
    }

    private func tabHelp(_ page: Page) -> String {
        switch page {
        case .talk: return "Talk to HeyMate"
        case .chat: return "Everything you and HeyMate have said"
        case .ideas: return "Things HeyMate can take on today"
        case .usage: return "How much of your AI plans is used"
        case .mates: return "What your mates need from you"
        }
    }

    private func icon(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(DS.Glyph.regular)
                .foregroundStyle(DS.Colors.textSecondary)
                .frame(width: 30, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(NotchPressStyle()).pointerCursor().help(label).accessibilityLabel(label)
    }

    /// Every page kept laid out lies on top of the others, and the panel is
    /// as tall as the shown one alone. Nothing is stacked while they swap.
    private var pageView: some View {
        Group {
            if mounted.contains(.talk) { talkPage } else { Color.clear }
        }
        .frame(maxWidth: .infinity)
        .frame(height: shown == .talk ? nil : sheetHeight(shown) + NotchSheetShape.topGap, alignment: .top)
        .overlay(alignment: .top) { sheets }
    }

    private func sheetHeight(_ page: Page) -> CGFloat {
        let room = maximumHeight - max(topInset, 8) - 150
        switch page {
        case .talk: return 0
        case .chat: return min(430, room)
        case .ideas: return min(330, room)
        case .usage: return min(380, room)
        case .mates: return min(360, room)
        }
    }

    private var talkPage: some View {
        let isShown = shown == .talk
        return VStack(spacing: 0) {
            Button(action: talk) { NotchFace(mate: companionManager.heyMate, size: NotchSheetShape.faceSize, expression: expression) }
                .buttonStyle(NotchPressStyle())
                .pointerCursor()
                .help(micHelp)
                .accessibilityLabel(micHelp)
                .scaleEffect(isShown ? 1 : 0.76)
            VStack(spacing: 0) {
                wordsView.padding(.top, 14)
                under
            }
            .offset(x: NotchMorph.offset(of: .talk, from: shown))
        }
        .padding(.horizontal, 38).padding(.top, NotchSheetShape.faceTop)
        .fixedSize(horizontal: false, vertical: true)
        // Out of sight the face holds still.
        .environment(\.companionMotionSuppressed, reducesNotchMotion || !isShown)
        .modifier(NotchPageFade(isShown: isShown, isStill: reducedMotion))
        .onAppear { reveal(afterLayout: true) }
    }

    private var sheets: some View {
        let amount: CGFloat = shown == .talk ? 0 : 1
        return ZStack(alignment: .top) {
            PaperSurface(cornerRadius: 0)
            ForEach(pages.filter { $0 != .talk && mounted.contains($0) }, id: \.self) { page in
                sheet(page)
                    .frame(maxWidth: .infinity)
                    .frame(height: sheetHeight(page))
                    .padding(.horizontal, NotchSheetShape.sideGap).padding(.top, NotchSheetShape.topGap)
                    .offset(x: shown == .talk ? 0 : NotchMorph.offset(of: page, from: shown))
                    .modifier(NotchPageFade(isShown: page == shown, isStill: reducedMotion))
                    .onAppear { reveal(afterLayout: true) }
            }
        }
        // No taller than the panel, however tall a hidden page is.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .clipShape(NotchSheetShape(amount: amount))
        .contentShape(NotchSheetShape(amount: amount))
        .animation(motion(shown == .talk ? .easeIn(duration: 0.2).delay(0.06) : .easeOut(duration: 0.1))) { $0.opacity(amount) }
        .allowsHitTesting(shown != .talk)
    }

    @ViewBuilder
    private func sheet(_ page: Page) -> some View {
        switch page {
        case .talk: EmptyView()
        case .chat:
            DayChatView(companionManager: companionManager, inbox: inbox, place: .notchPage, onOpenSection: { _ in openThread() })
        case .ideas:
            NotchTodayProposals(companionManager: companionManager, floating: true, standaloneCard: true,
                                onSpreadChanged: { if $0 { onSpreadIdeas() } }, onCloseHome: onClose, inbox: inbox)
        case .usage: NotchUsageCard(companionManager: companionManager)
        case .mates: NotchMatesInboxCard(companionManager: companionManager, inbox: inbox)
        }
    }

    private var shape: UnevenRoundedRectangle {
        let radius = NotchTalkLayout.bottomRadius
        let top: CGFloat = topInset > 0 ? 0 : radius
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                      bottomTrailingRadius: radius, topTrailingRadius: top, style: .continuous)
    }

    private var surface: some View { shape.fill(Color.black) }

    private var expression: MateFaceExpression {
        if connectors.pendingRequest != nil || focusedAsk != nil { return .attention }
        if phase == .resting, let run = focusedRun ?? attachedRun { return .agent(run.status) }
        return NotchFace.expression(state: companionManager.state,
                                    streaming: !companionManager.streamingAssistantText.isEmpty,
                                    isWorking: false, needsYou: false)
    }

    // MARK: Words

    private var words: NotchWords {
        if let request = connectors.pendingRequest {
            return NotchWords(small: "needs your ok", big: ConnectorToolCallDescription.spokenQuestion(for: request))
        }
        if phase == .listening {
            return .talk(phase: .listening, heard: companionManager.heardText, live: "", exchange: nil)
        }
        if let ask = focusedAsk { return ask.words(companionManager) }
        if let run = focusedRun { return runWords(run) }
        return .talk(phase: phase, heard: companionManager.heardText, live: liveReply, exchange: exchange)
    }

    /// Guided replies play one step at a time through the caption.
    private var liveReply: String {
        let text = companionManager.cursorCaptionProgress != nil || companionManager.streamingAssistantText.isEmpty
            ? companionManager.cursorCaptionText : companionManager.streamingAssistantText
        return NotchWords.readable(text)
    }

    private func runWords(_ run: AgentRun) -> NotchWords {
        let title = NotchWords.oneLine(run.title, limit: 90)
        switch run.status {
        case .succeeded:
            let answer = run.finalAnswer.map(NotchWords.readable) ?? ""
            return NotchWords(small: title, big: answer.isEmpty ? "done." : answer)
        case .failed:
            return NotchWords(small: title, big: run.error.isEmpty ? "that didn't work." : NotchWords.oneLine(run.error, limit: 220))
        default:
            return NotchWords(small: run.statusLine, big: title)
        }
    }

    private var wordsView: some View {
        let words = words
        let size = NotchWords.size(for: words.big)
        let isLong = size < 20
        return VStack(spacing: isLong ? 14 : 8) {
            if !words.small.isEmpty {
                Text(words.small)
                    .font(.system(size: 15))
                    .foregroundStyle(Color(hex: "#A4A4AC"))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            NotchFittedScroll(limit: max(110, min(250, maximumHeight - 450)), followsEnd: phase == .answering) {
                Text(words.big)
                    .font(.system(size: size, weight: isLong ? .regular : .semibold, design: isLong ? .default : .rounded))
                    .foregroundStyle(DS.Colors.textPrimary)
                    .lineSpacing(isLong ? 4 : 1)
                    .multilineTextAlignment(isLong ? .leading : .center)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: isLong ? .leading : .center)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 36)
        // Combining skips the words inside the scroll view, so say them here.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([words.small, words.big].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits([.isStaticText, .updatesFrequently])
    }

    // MARK: Under the words

    @ViewBuilder
    private var under: some View {
        if let request = connectors.pendingRequest {
            TalkCallCard(companionManager: companionManager, request: request, room: cardRoom).padding(.top, 22)
        } else if phase == .listening {
            EmptyView()
        } else if let ask = focusedAsk {
            askCard(ask).padding(.top, 22)
        } else if let run = focusedRun {
            jobCard(run).padding(.top, 22)
        } else if phase != .thinking {
            if let reel = reel {
                NotchReelStrip(reel: reel) { openThread() }.padding(.top, 18)
            }
            if let run = attachedRun {
                Group {
                    if run.status.needsUser { askCard(.run(run), titled: true) } else { jobCard(run) }
                }
                .padding(.top, 22)
            } else if exchange == nil, liveReply.isEmpty {
                starters.padding(.top, 20)
            } else {
                followUps
            }
        }
    }

    private var reel: ChatReel? {
        if phase == .answering, let live = companionManager.cursorCaptionReel ?? companionManager.streamingAssistantReel { return live }
        guard companionManager.streamingAssistantText.isEmpty else { return nil }
        return exchange?.answer.flatMap { ChatReelParser.firstReel(in: $0.text) }
    }

    private var ideaCount: Int {
        let active = Set(companionManager.mates.filter { !$0.archived }.map(\.id))
        return MateInboxItem.todayProposals(in: inbox.items, for: active).count
    }

    private var starters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { starterButtons }
            VStack(spacing: 8) { starterButtons }
        }
    }

    @ViewBuilder
    private var starterButtons: some View {
        if ideaCount > 0 {
            Button(ideaCount == 1 ? "1 idea for today" : "\(ideaCount) ideas for today") { state.page = .ideas }
                .buttonStyle(NotchTalkButtonStyle(kind: .cream))
        }
        ForEach(["what's on my screen?", "what's left today?"], id: \.self) { text in
            Button(text) { send(text) }.buttonStyle(NotchTalkButtonStyle(kind: .dim))
        }
    }

    @ViewBuilder
    private var followUps: some View {
        if phase == .resting, let answer = exchange?.answer, answer.id == session.messages.last?.id, ReplyFollowUps.isEnabled,
           !companionManager.areReplyFollowUpsPaused, !companionManager.dismissedReplyFollowUps.contains(answer.id),
           !answer.followUpActions.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { followUpButtons(answer) }
                VStack(spacing: 8) { followUpButtons(answer) }
            }
            .padding(.top, 20)
            .onAppear { companionManager.noteReplyFollowUpsPresented(answer.id) }
            .id(answer.id)
        }
    }

    private func followUpButtons(_ answer: ChatMessage) -> some View {
        ForEach(Array(answer.followUpActions.prefix(3).enumerated()), id: \.offset) { index, action in
            Button(action.label) { companionManager.selectReplyFollowUp(action, messageID: answer.id, asTalk: true) }
                .buttonStyle(NotchTalkButtonStyle(kind: index == 0 ? .cream : .dim))
                .help(action.request)
        }
    }

    // MARK: Cards

    private var cardRoom: CGFloat { max(96, min(200, maximumHeight - 480)) }

    private func askCard(_ ask: NotchAsk, titled: Bool = false) -> some View {
        TalkAskCard(companionManager: companionManager, ask: ask, title: titled ? ask.words(companionManager).big : nil,
                    room: cardRoom, onAnswer: { answer(ask.id, $0) }, onOpenChat: { openThread($0) })
    }

    private func jobCard(_ run: AgentRun) -> some View {
        TalkJobCard(companionManager: companionManager, run: run) { notice = $0 }
    }

    // MARK: Composer

    private var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var composer: some View {
        HStack(spacing: 8) {
            if phase == .listening {
                Text("listening")
                    .font(.system(size: 17)).foregroundStyle(Color(hex: "#A4A4AC"))
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            } else {
                TextField("", text: $draft, prompt: Text(focusedAsk?.takesWords == true ? "say or type your answer" : "say it, or type it")
                    .foregroundStyle(Color(hex: "#A4A4AC")), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .foregroundStyle(DS.Colors.textPrimary)
                    .lineLimit(1...4)
                    .focused($composing)
                    .onSubmit(sendDraft)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .accessibilityLabel("Type to HeyMate")
            }
            if hasDraft, phase != .listening {
                Button(action: sendDraft) {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DS.Colors.paperInk)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(DS.Colors.atWork))
                }
                .buttonStyle(NotchPressStyle()).pointerCursor()
                .help("Send").accessibilityLabel("Send")
            } else {
                Button(action: talk) {
                    NotchMicBars(level: phase == .listening ? companionManager.currentAudioPowerLevel : nil, isStill: reducedMotion)
                        .frame(width: 52, height: 40)
                        .background(Capsule(style: .circular).fill(DS.Colors.atWork))
                }
                .buttonStyle(NotchPressStyle()).pointerCursor()
                .help(micHelp).accessibilityLabel(micHelp)
            }
        }
    }

    private var micHelp: String { phase == .listening ? "That's all" : "Talk to HeyMate" }

    // MARK: Notes

    private var sideNotes: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 18) { ForEach(waitingNotes) { askNote($0, tilt: -5) } }
                .frame(width: NotchTalkLayout.noteWidth)
            Spacer(minLength: 0)
            VStack(spacing: 18) { ForEach(jobNotes) { jobNote($0, tilt: 4) } }
                .frame(width: NotchTalkLayout.noteWidth)
        }
        .frame(width: NotchTalkLayout.panelWidth + 2 * (NotchTalkLayout.noteGap + NotchTalkLayout.noteWidth))
        .padding(.top, max(topInset, 24) + 52)
        .animation(motion(.spring(response: 0.42, dampingFraction: 0.8)), value: waitingNotes.map(\.id))
        .animation(motion(.spring(response: 0.42, dampingFraction: 0.8)), value: jobNotes.map(\.id))
    }

    private func askNote(_ ask: NotchAsk, tilt: Double) -> some View {
        note(id: ask.id, small: "needs you", title: ask.title, fill: DS.Colors.needsYou, ink: DS.Colors.needsYouInk, tilt: tilt) {
            EmptyView()
        } action: { focus = .ask(ask.id); state.page = .talk }
    }

    private func jobNote(_ run: AgentRun, tilt: Double) -> some View {
        note(id: run.id, small: run.statusLine, title: NotchWords.oneLine(run.title, limit: 70),
             fill: run.status == .failed ? DS.Colors.paper : DS.Colors.atWork, ink: DS.Colors.atWorkInk, tilt: tilt) {
            if !run.status.isTerminal {
                NotchStepMarks(done: NotchJobStep.marks(for: run), color: DS.Colors.paperInk, height: 9, isStill: reducedMotion)
                    .padding(.top, 10)
            }
        } action: { focus = .run(run.id); state.page = .talk }
    }

    private func note<Extra: View>(id: UUID, small: String, title: String, fill: Color, ink: Color, tilt: Double,
                                   @ViewBuilder extra: () -> Extra, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                Text(small).font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
                Text(title)
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .foregroundStyle(DS.Colors.paperInk)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
                    .padding(.top, 5)
                extra()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 19).padding(.vertical, 17)
            .frame(width: NotchTalkLayout.noteWidth)
            .background {
                // Shadow on the sheet alone, so the words on it stay clean.
                RoundedRectangle(cornerRadius: 15, style: .continuous).fill(fill)
                    .shadow(color: .black.opacity(0.26), radius: 12, y: 8)
            }
            .rotationEffect(.degrees(reducedMotion ? 0 : tilt))
        }
        .buttonStyle(NotchPressStyle())
        .pointerCursor()
        .onHover { track(id.uuidString, $0) }
        .onDisappear { track(id.uuidString, false) }
        .transition(.scale(scale: 0.7).combined(with: .opacity))
        .accessibilityLabel("\(small), \(title)")
    }

    // MARK: Actions

    private func talk() {
        if companionManager.isSilentModeEnabled {
            composing = true
            notice = "silent mode is on, so type it."
            return
        }
        companionManager.toggleTalkFromNotch()
    }

    private func sendDraft() {
        guard hasDraft else { return }
        if let ask = focusedAsk, ask.takesWords {
            if answer(ask.id, draft) { draft = "" }
        } else if send(draft) {
            draft = ""
        }
    }

    @discardableResult
    private func send(_ text: String) -> Bool {
        guard companionManager.sendTypedMessage(text, asHeyMateTalk: true) else {
            notice = companionManager.commandBarFeedback
            return false
        }
        focus = .talk
        // In the chat the words land in front of you already.
        if state.page != .chat { state.page = .talk }
        return true
    }

    @discardableResult
    private func answer(_ id: UUID, _ text: String) -> Bool {
        let sent = companionManager.answerMateInboxItem(id: id, answer: text)
        if sent { focus = .talk }
        notice = sent ? "got it. carrying on." : "I couldn't pass that on. open the chat to answer."
        return sent
    }

    private func openThread(_ owner: AgentChatOwner? = nil) {
        companionManager.openHeyMateThread(owner)
    }
}

// MARK: - Pieces

/// A page that stays laid out while another one is on screen.
private struct NotchPageFade: ViewModifier {
    let isShown: Bool
    let isStill: Bool

    func body(content: Content) -> some View {
        content
            // Fades as one picture: cards and their shadows used to show through each other.
            .compositingGroup()
            .animation(isStill ? nil : isShown ? NotchMorph.arrive : NotchMorph.leave) { $0.opacity(isShown ? 1 : 0) }
            .allowsHitTesting(isShown)
            .disabled(!isShown)
            .accessibilityHidden(!isShown)
    }
}

private struct NotchPageTabStyle: ButtonStyle {
    let isCurrent: Bool
    @State private var isHovered = false
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Capsule(style: .circular).fill(!isCurrent && (isHovered || isFocused) ? DS.Colors.surface2 : .clear))
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
            .pointerCursor()
    }
}

struct NotchTalkButtonStyle: ButtonStyle {
    /// `ink` and `outline` go on paper, `cream` and `dim` on the black.
    enum Kind { case ink, outline, plain, cream, dim }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View { Label(kind: kind, configuration: configuration) }

    private struct Label: View {
        let kind: Kind
        let configuration: ButtonStyleConfiguration
        @State private var hovered = false
        @Environment(\.accessibilityReduceMotion) private var reducesMotion

        var body: some View {
            let shape = Capsule(style: .circular)
            configuration.label
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(kind == .ink || kind == .dim ? Color(hex: "#F5F5F7") : DS.Colors.paperInk)
                .underline(kind == .plain && hovered)
                .lineLimit(1)
                .padding(.horizontal, kind == .plain ? 6 : 18)
                .frame(minHeight: 40)
                .background(shape.fill(fill))
                .overlay { if kind == .outline { shape.strokeBorder(DS.Colors.paperInk, lineWidth: 2) } }
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reducesMotion ? 0.97 : 1)
                .onHover { hovered = $0 }
                .pointerCursor()
        }

        private var fill: Color {
            switch kind {
            case .ink: return hovered ? Color(hex: "#2E2E31") : DS.Colors.paperInk
            case .outline: return hovered ? .black.opacity(0.08) : .clear
            case .plain: return .clear
            case .cream: return hovered ? .white : DS.Colors.paper
            case .dim: return hovered ? Color(hex: "#2E2E31") : Color(hex: "#1E1E20")
            }
        }
    }
}

struct NotchPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reducesMotion ? 0.97 : 1)
    }
}

/// As tall as its content up to `limit`, then it scrolls.
struct NotchFittedScroll<Content: View>: View {
    let limit: CGFloat
    var followsEnd = false
    @ViewBuilder var content: () -> Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                content()
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { height = proxy.size.height }
                                .onChange(of: proxy.size.height) { _, new in
                                    height = new
                                    if followsEnd { reader.scrollTo("end", anchor: .bottom) }
                                }
                        }
                    }
                Color.clear.frame(height: 0).id("end")
            }
            .scrollIndicators(height > limit ? .automatic : .never)
            .scrollDisabled(height <= limit)
            .frame(height: max(1, min(height, limit)))
        }
    }
}

/// Finished steps as solid bars and the live one as a breathing half bar.
struct NotchStepMarks: View {
    let done: Int
    let color: Color
    var width: CGFloat? = nil
    let height: CGFloat
    var isStill = false
    @State private var breathes = false

    var body: some View {
        HStack(spacing: height * 0.6) {
            ForEach(0..<done, id: \.self) { _ in bar(1) }
            bar(1)
                .animation(isStill ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    $0.opacity(isStill ? 0.4 : breathes ? 0.65 : 0.25)
                }
        }
        .onAppear { breathes = !isStill }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(done == 1 ? "1 step done" : "\(done) steps done")
    }

    private func bar(_ opacity: Double) -> some View {
        Capsule().fill(color.opacity(opacity)).frame(width: width, height: height)
    }
}

struct NotchSpinner: View {
    let isStill: Bool
    @State private var turning = false

    var body: some View {
        Circle().stroke(DS.Colors.paperInk.opacity(0.16), lineWidth: 2.4)
            .overlay { Circle().trim(from: 0, to: 0.27).stroke(DS.Colors.paperInk, style: .init(lineWidth: 2.4, lineCap: .round)) }
            .frame(width: 14, height: 14)
            // Scoped to the turn: a repeating animation on the whole view also
            // catches its first layout and leaves it swinging out of place.
            .animation(isStill ? nil : .linear(duration: 0.9).repeatForever(autoreverses: false)) {
                $0.rotationEffect(.degrees(turning ? 360 : 0))
            }
            .onAppear { turning = !isStill }
    }
}

/// The voice mark. Still at rest, moved by the microphone while listening.
struct NotchMicBars: View {
    let level: CGFloat?
    let isStill: Bool
    private static let rest: [CGFloat] = [8, 14, 18, 11, 6]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.rest.indices, id: \.self) { index in
                Capsule().fill(DS.Colors.paperInk).frame(width: 2, height: height(index))
            }
        }
        .animation(isStill ? nil : .easeOut(duration: 0.09), value: level)
        .accessibilityHidden(true)
    }

    private func height(_ index: Int) -> CGFloat {
        guard let level, !isStill else { return Self.rest[index] }
        return Self.rest[index] * (0.35 + 0.85 * min(max(level, 0), 1))
    }
}

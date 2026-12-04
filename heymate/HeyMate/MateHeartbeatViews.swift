//
//  MateHeartbeatViews.swift
//  HeyMate
//
//  The heartbeat's proposal in Waiting on You (Approve, Skip, Adjust). Its
//  per-mate settings live in agent settings › Proactive
//  (MateSettingsProactivePane.swift).
//

import SwiftUI

private func proposalCadenceText(_ schedule: RoutineSchedule, fallback: @autoclosure () -> String) -> String {
    if SetupLocalization.isArabic { return RoutinePhraseParser.arabicInstruction(for: schedule) }
    if SetupLocalization.isSpanish { return RoutinePhraseParser.spanishInstruction(for: schedule) }
    return fallback()
}

struct NotchTodayProposals: View {
    @ObservedObject var companionManager: CompanionManager
    var floating = false
    var standaloneCard = false
    var onDetailChanged: (Bool) -> Void = { _ in }
    /// The notch home widens while the deck is spread out.
    var onSpreadChanged: (Bool) -> Void = { _ in }
    var onCloseHome: () -> Void = {}
    /// Snapshot renders open the deck already spread.
    var startsSpread = false
    @ObservedObject var inbox: MateInboxStore = .shared
    @ObservedObject private var heartbeats = MateHeartbeatStore.shared
    @State private var lastRequestedMateID: UUID?
    @State private var checkInNotice: String?
    @ObservedObject private var notchUsage = NotchUsageStore.shared
    @State private var isExpanded = false
    @State private var selectedID: UUID?
    @State private var pinnedID: UUID?
    @State private var feedback: String?
    @State private var planHover = TodayPlanHover()
    /// The card whose Adjust box is open, and what has been typed in it.
    @State private var adjustingID: UUID?
    @State private var adjustment = ""
    @FocusState private var adjustmentFocused: Bool
    /// Bumped on a click so that card plays its paper stretch.
    @State private var stretches: [UUID: Int] = [:]
    /// The plan sheet's measured height, so the cards below make room for it.
    @State private var planSheetHeight: CGFloat = 330
    @State private var hoverExit: Task<Void, Never>?
    @State private var deckPhase = TodayDeckPhase.stack
    @State private var showsAll = false
    @State private var deckMotion: Task<Void, Never>?
    /// Where tiles fly out of (the "N things" card) and where each lands.
    @State private var deckSource = CGPoint.zero
    @State private var tileCenters: [UUID: CGPoint] = [:]
    @State private var detailRetraction: Task<Void, Never>?
    @State private var lastProposalExpiry = Date.distantPast
    fileprivate enum FocusTarget: Hashable {
        case showSuggestions, showAllSuggestions, retractSuggestions, proposal(UUID), closePlan(UUID)
        case taskInstructions(UUID), planAction(UUID, MateHeartbeatAction)
        case recurring(UUID, RecurringField)

        enum RecurringField: Hashable {
            case schedule, adjust, dismiss, task, cadence, review, cancel, instructions
        }

        var proposalID: UUID? {
            switch self {
            case .proposal(let id): id
            default: planID
            }
        }

        var planID: UUID? {
            switch self {
            case .closePlan(let id), .taskInstructions(let id), .planAction(let id, _), .recurring(let id, _): id
            default: nil
            }
        }
    }
    @FocusState private var focusedControl: FocusTarget?
    @State private var pendingDeckFocus: FocusTarget?
    @State private var dismissedFocusedPlan: UUID?
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    private var focusedID: UUID? {
        guard case .proposal(let id) = focusedControl else { return nil }
        return id
    }

    private var proposals: [MateInboxItem] {
        let activeMateIDs = Set(activeMates.map(\.id))
        return MateInboxItem.todayProposals(in: inbox.items, for: activeMateIDs,
                                           now: max(.now, lastProposalExpiry))
    }

    private var activeMates: [Mate] { companionManager.mates.filter { !$0.archived } }

    private var deckItems: [MateInboxItem] { proposals }

    private var defaultMate: Mate? {
        activeMates.first { $0.id == companionManager.mateDirectory.defaultMateID } ?? activeMates.first
    }

    private func deckStripDetail(_ count: Int) -> String {
        count == 0 ? SetupLocalization.text(standaloneCard ? (heartbeats.runningMateID != nil ? "Looking" : "Nothing yet") : "Example")
            : SetupLocalization.format("%lld waiting", count)
    }

    private func deckTitle(_ count: Int) -> String {
        return count == 1 ? SetupLocalization.text("1 thing I can take off your plate")
            : SetupLocalization.format("%lld things I can take off your plate", count)
    }

    /// Refresh asks the default mate to look at what is on screen, saved memory
    /// and recent asks, and deal a fresh hand. The chevron keeps per-mate check-ins.
    private var checkInMenu: some View {
        Menu {
            Section(SetupLocalization.text("Check in with")) {
                ForEach(activeMates) { mate in
                    Button(mate.name) {
                        checkInNotice = companionManager.runMateHeartbeatNow(mateID: mate.id)
                        if checkInNotice == nil { lastRequestedMateID = mate.id }
                    }
                    .disabled(heartbeats.runningMateID != nil)
                }
            }
            Menu(SetupLocalization.text("Check-in settings")) {
                ForEach(activeMates) { mate in
                    Button(mate.name) { companionManager.openMateSettings(mateID: mate.id, section: .proactive) }
                }
            }
        } label: {
            Label(SetupLocalization.text("Refresh"), systemImage: "arrow.clockwise")
                .font(DS.Fonts.caption)
        } primaryAction: {
            refreshToday()
        }
        .fixedSize()
        .disabled(activeMates.isEmpty || !companionManager.hasCompletedOnboarding)
        .help(SetupLocalization.text("Your mate looks at what you have open, what it remembers and what you asked lately, then suggests fresh work. Uses one turn on your plan."))
        .accessibilityIdentifier("notch-today-check-in")
    }

    private func refreshToday() {
        TodayDeckSound.refresh.play()
        feedback = nil
        checkInNotice = nil
        // A check-in already running will land its suggestions; don't queue another.
        guard heartbeats.runningMateID == nil else { return }
        let order = (defaultMate.map { [$0] } ?? []) + activeMates.filter { $0.id != defaultMate?.id }
        var notice: String?
        for mate in order {
            notice = companionManager.runMateHeartbeatNow(mateID: mate.id)
            if notice == nil { lastRequestedMateID = mate.id; return }
        }
        checkInNotice = notice
    }

    var body: some View {
        let available = deckItems
        let nextExpiry = available.compactMap { $0.proposal?.expiresAt }.min()
        todayContent(available)
            .task(id: nextExpiry) {
                guard let nextExpiry else { return }
                while nextExpiry > .now {
                    do { try await Task.sleep(for: .seconds(min(86_400, nextExpiry.timeIntervalSinceNow))) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                if standaloneCard, let id = focusedControl?.proposalID,
                   available.contains(where: { $0.id == id && $0.proposal?.isExpired() == true }) {
                    // Move focus before SwiftUI removes the expired controls.
                    focusedControl = proposals.isEmpty ? nil : .retractSuggestions
                }
                lastProposalExpiry = nextExpiry
            }
    }

    @ViewBuilder
    private func todayContent(_ available: [MateInboxItem]) -> some View {
        let items = available.prefix(TodayDeckPhase.previewCount)
        if standaloneCard {
            floatingGallery(available)
        } else if floating {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    DSSectionLabel(title: SetupLocalization.text("Today"))
                    Spacer()
                    if available.count > items.count {
                        Text(SetupLocalization.format("%lld of %lld", items.count, available.count))
                            .font(DS.Fonts.micro)
                            .monospacedDigit()
                            .foregroundStyle(DS.Colors.textSecondary)
                    }
                }
                if available.isEmpty {
                    Text(feedback ?? SetupLocalization.text("No suggestions yet."))
                        .font(DS.Fonts.caption)
                        .foregroundStyle(DS.Colors.textSecondary)
                } else {
                    proposalList(Array(items))
                }
            }
            .environment(\.layoutDirection, contentDirection)
            .onChange(of: items.contains { $0.id == selectedID }) { _, showing in
                onDetailChanged(showing)
            }
        } else if !available.isEmpty {
            DisclosureGroup(isExpanded: $isExpanded) {
                proposalList(Array(items)).padding(.top, 6)
            } label: {
                Label(SetupLocalization.format("%@ · %@", SetupLocalization.text("Today"), suggestionCount(available.count)), systemImage: "sun.horizon")
                    .font(DS.Fonts.control)
            }
            .disclosureGroupStyle(.ds)
            .padding(10)
            .dsSurface(.card)
            .environment(\.layoutDirection, contentDirection)
        } else if let feedback {
            Text(feedback).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
        }
    }

    private func floatingGallery(_ available: [MateInboxItem]) -> some View {
        let count = available.count
        let items = Array(available.prefix(showsAll ? count : TodayDeckPhase.previewCount))
        let active = items.first { $0.id == selectedID }
        return ZStack(alignment: .top) {
            if deckPhase.showsGallery {
                spreadDeck(items, active: active, count: count)
                    .transition(.opacity)
            } else {
                // The card fills its column so it lines up with the usage panel;
                // a check-in message, when there is one, sits on the card itself.
                heroCard(available)
                    .overlay(alignment: .bottomLeading) {
                        if let message = feedback ?? checkInNotice {
                            Text(message)
                                .font(DS.Fonts.caption)
                                .foregroundStyle(DS.Colors.paperInkSecondary)
                                .lineLimit(2)
                                .frame(maxWidth: 260, alignment: .leading)
                                .padding(.leading, 26)
                                .padding(.bottom, 20)
                        }
                    }
                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }
        .coordinateSpace(.named(Self.deckSpace))
        .environment(\.layoutDirection, contentDirection)
        .animation(motion(.easeOut(duration: 0.22)), value: active?.id)
        .animation(motion(.easeOut(duration: 0.20)), value: deckPhase.showsGallery)
        .animation(motion(.easeOut(duration: 0.20)), value: showsAll)
        .onDisappear {
            detailRetraction?.cancel()
            resetGallery()
            onSpreadChanged(false)
        }
        .onChange(of: deckPhase.showsGallery) { _, spread in onSpreadChanged(spread) }
        .onAppear {
            guard startsSpread, !deckPhase.showsGallery, count > 0 else { return }
            showsAll = true
            deckPhase = .gallery
            pinnedID = available.first?.id
            selectedID = pinnedID
        }
        .onChange(of: deckPhase) { _, phase in
            guard let focus = pendingDeckFocus,
                  phase == (focus == .showSuggestions ? .stack : .gallery) else { return }
            focusedControl = focus
            pendingDeckFocus = nil
        }
        .onChange(of: motionDisabled) { _, disabled in
            guard disabled else { return }
            deckMotion?.cancel()
            deckPhase = deckPhase.settled
            if deckPhase == .stack { showsAll = false }
        }
        .onChange(of: heartbeats.runningMateID) { _, running in
            if running != nil { checkInNotice = nil }
        }
        .onReceive(companionManager.$proposalAdjustmentResult) { value in
            guard let (result, id) = value else { return }
            companionManager.proposalAdjustmentResult = nil
            if adjustingID == id { endAdjust() }
            TodayDeckSound.approve.play()
            finish(result, proposalID: id)
        }
        .onChange(of: selectedID) { _, selected in
            if adjustingID != nil, selected != adjustingID { endAdjust() }
        }
        .onDisappear { if adjustingID != nil { endAdjust() } }
        .task {
            // An empty home looks on its own, at most every half hour.
            guard standaloneCard, available.isEmpty, heartbeats.runningMateID == nil,
                  companionManager.hasCompletedOnboarding, let mate = defaultMate,
                  Date().timeIntervalSince(heartbeats.mate(mate.id).lastRunAt ?? .distantPast) > 30 * 60 else { return }
            refreshToday()
        }
        .onChange(of: available.isEmpty) { _, empty in
            if empty { resetGallery() }
        }
        .onChange(of: items.contains { $0.id == selectedID }) { _, showing in
            detailRetraction?.cancel()
            if showing || motionDisabled {
                onDetailChanged(showing)
            } else {
                detailRetraction = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(230))
                    guard !Task.isCancelled else { return }
                    onDetailChanged(false)
                }
            }
        }
    }

    // MARK: Hero card

    private func heroCard(_ available: [MateInboxItem]) -> some View {
        let count = available.count
        let preview = Array(available.prefix(TodayDeckPhase.previewCount))
        return VStack(spacing: 0) {
            HStack(spacing: 5) {
                Text(SetupLocalization.text("Today’s ideas")).fontWeight(.semibold)
                Text("·").foregroundStyle(DS.Colors.paperInkSecondary)
                Text(deckStripDetail(count))
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                    .monospacedDigit()
            }
            .font(DS.Fonts.caption)
            .foregroundStyle(DS.Colors.paperInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .overlay(alignment: .trailing) { stripRefresh.padding(.trailing, 10) }
            .background(DS.Colors.paperStrip)
            .zIndex(1)

            if preview.isEmpty {
                if standaloneCard {
                    lookingCard
                } else {
                    ScrollView(showsIndicators: false) { exampleSuggestion.padding(18) }
                }
            } else {
                GeometryReader { proxy in
                    // The stack takes the right half and runs past the card's
                    // edge, so it reads as a pile of real cards, not a thumbnail.
                    let stackWidth: CGFloat = min(200, proxy.size.width * 0.4)
                    // Leave room for the next idea to peek in at the edge.
                    let stripX = proxy.size.width - stackWidth - 56
                    ZStack(alignment: .topLeading) {
                        // Swipe sideways through the ideas; the next one peeks past the edge.
                        ideaStrip(Array(available.prefix(12)), cardWidth: stackWidth, cardHeight: 140)
                            .frame(width: proxy.size.width - stripX, height: 170, alignment: .leading)
                            .offset(x: stripX, y: 18)
                        VStack(alignment: .leading, spacing: 8) {
                            // The card fills the notch home, so it carries the greeting.
                            Text(NotchUnifiedHome.greetingLine(name: NotchUnifiedHome.firstName, date: .now))
                                .font(DS.Fonts.caption.weight(.semibold))
                                .foregroundStyle(DS.Colors.paperInkSecondary)
                            Text(deckTitle(count))
                                .font(.system(size: 21, weight: .bold, design: .rounded))
                                .foregroundStyle(DS.Colors.paperInk)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(SetupLocalization.text("Pick what I take on today."))
                                .font(DS.Fonts.bodyLarge)
                                .foregroundStyle(DS.Colors.paperInkSecondary)
                            mateFaces(preview).padding(.top, 6)
                        }
                        // Stop short of the idea cards so the title never runs under them.
                        .frame(width: max(150, stripX - 34), alignment: .leading)
                        .padding(.leading, 22)
                        .frame(maxHeight: .infinity, alignment: .center)
                        .padding(.bottom, 40)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
                .overlay(alignment: .bottom) {
                    Button {
                        pendingDeckFocus = focusedControl == .showSuggestions ? .retractSuggestions : nil
                        showsAll = true
                        drawGallery(from: 0, to: count)
                    } label: {
                        Label(SetupLocalization.format("See all %lld", count), systemImage: "rectangle.stack.fill")
                    }
                    .dsCapsuleButtonStyle(.primary, height: DS.ControlSize.large)
                    .focused($focusedControl, equals: .showSuggestions)
                    .accessibilityIdentifier("notch-today-see-all")
                    .padding(.bottom, 16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { paperSurface(cornerRadius: 22) }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// Refresh, quiet on the card's header strip; the arrow opens per-mate options.
    private var stripRefresh: some View {
        checkInMenu
            .menuStyle(.button)
            .buttonStyle(.plain)
            .labelStyle(.iconOnly)
            .foregroundStyle(DS.Colors.paperInkSecondary)
            .environment(\.colorScheme, .light)
    }

    private func mateFaces(_ items: [MateInboxItem]) -> some View {
        let ids = items.reduce(into: [UUID]()) { ids, item in
            if !ids.contains(item.mateID) { ids.append(item.mateID) }
        }
        let mates = ids.compactMap { id in companionManager.mates.first { $0.id == id } }
        return HStack(spacing: -6) {
            ForEach(mates) { mate in
                MateFaceView(mate: mate, size: 26)
                    .padding(2)
                    .background(Circle().fill(Color.white))
                    .overlay(Circle().strokeBorder(DS.Colors.paperRule))
            }
        }
        .accessibilityHidden(true)
    }

    /// The ideas as a row of small cards you scroll sideways through.
    private func ideaStrip(_ items: [MateInboxItem], cardWidth: CGFloat, cardHeight: CGFloat) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(items) { item in
                    if let proposal = item.proposal {
                        ideaCard(item, proposal)
                            .frame(width: cardWidth, height: cardHeight)
                            .onTapGesture {
                                showsAll = true
                                drawGallery(from: 0, to: items.count)
                                selectedID = item.id
                                pinnedID = item.id
                            }
                            .pointerCursor()
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                    }
                }
            }
            .padding(.vertical, 12)
            .padding(.trailing, 40)
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.never)
        .scrollClipDisabled()
    }

    private func ideaCard(_ item: MateInboxItem, _ proposal: MateHeartbeatProposal) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                if let mate = companionManager.mates.first(where: { $0.id == item.mateID }) {
                    MateFaceView(mate: mate, size: 14)
                }
                Text((proposal.effortLine ?? proposal.source ?? item.mateName).uppercased())
                    .font(DS.Fonts.micro)
                    .tracking(0.6)
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .background(DS.Colors.paperStrip)
            Text(proposal.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DS.Colors.paperInk)
                .lineLimit(4)
                .padding(11)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.Colors.paperRule))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
    }

    private func paperSurface(cornerRadius: CGFloat) -> some View {
        PaperSurface(cornerRadius: cornerRadius)
    }

    // MARK: Spread deck

    private func spreadDeck(_ items: [MateInboxItem], active: MateInboxItem?, count: Int) -> some View {
        VStack(spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Button {
                    retractGallery(tileCount: items.count)
                } label: {
                    Label(SetupLocalization.text("Stack"), systemImage: "rectangle.stack")
                }
                .buttonStyle(NotchHomePillStyle())
                .accessibilityLabel(SetupLocalization.text("Retract suggestions"))
                .focused($focusedControl, equals: .retractSuggestions)
                .disabled(!deckPhase.acceptsActions)
                Spacer(minLength: 0)
                deckSourceCard(count: count)
                Spacer(minLength: 0)
                checkInMenu
                Button {
                    retractGallery(tileCount: items.count)
                    onCloseHome()
                } label: {
                    Image(systemName: "xmark").accessibilityLabel(SetupLocalization.text("Close"))
                }
                .buttonStyle(NotchHomePillStyle(round: true))
            }
            // Tiles slide out from under the source card.
            .zIndex(2)

            GeometryReader { proxy in
                ScrollView {
                    deckCluster(items, active: active, width: proxy.size.width)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .onChange(of: focusedControl) { previous, focus in
                            trackFocus(previous: previous, focus: focus, drawsOut: true)
                        }
                        .onChange(of: items.map(\.id)) { _, ids in trackItems(ids) }
                }
                .scrollIndicators(.never)
                .scrollClipDisabled()
            }

            if let feedback {
                Text(feedback).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
            }
        }
    }

    // MARK: Card cluster

    private static let tileSize = CGSize(width: 300, height: 232)
    /// Neighbours overlap a little sideways, like cards dropped on a desk.
    /// Rows never overlap, so every card's buttons stay reachable.
    private static let tileStep = CGSize(width: 282, height: 248)
    private static let sheetWidth: CGFloat = 304
    /// How far the plan sheet stays tucked under the open card's edge.
    private static let sheetTuck: CGFloat = 40
    private static let jitter: [CGFloat] = [0, 7, -4, 6, -6, 4, -7, 3]

    /// Rows of up to four tiles, each row centred, with a slight vertical jitter.
    static func clusterSlots(count: Int, width: CGFloat) -> (slots: [CGPoint], size: CGSize, perRow: Int) {
        guard count > 0 else { return ([], .zero, 1) }
        let fit = Int((width - (tileSize.width - tileStep.width)) / tileStep.width)
        let perRow = max(1, min(4, fit, count))
        let rows = (count + perRow - 1) / perRow
        let clusterWidth = CGFloat(perRow - 1) * tileStep.width + tileSize.width
        let height = CGFloat(rows - 1) * tileStep.height + tileSize.height + 32
        let slots = (0..<count).map { index in
            let row = index / perRow
            let inRow = min(perRow, count - row * perRow)
            let rowWidth = CGFloat(inRow - 1) * tileStep.width + tileSize.width
            let x = (clusterWidth - rowWidth) / 2 + tileSize.width / 2 + CGFloat(index % perRow) * tileStep.width
            let y = tileSize.height / 2 + 16 + CGFloat(row) * tileStep.height + jitter[index % jitter.count]
            return CGPoint(x: x, y: y)
        }
        return (slots, CGSize(width: clusterWidth, height: height), perRow)
    }

    /// Extra height a hovered card grows to show why it is suggested.
    static let expandedExtra: CGFloat = 104

    /// Where each card sits while one is open: the open card grows downward,
    /// its plan sheet slides out beside it, cards in its row part to make room
    /// for the sheet, and rows below move down past the card and the sheet.
    /// Nothing covers another card.
    /// More room again when the card's Adjust box is open.
    static let adjustExtra: CGFloat = 132

    static func openSlots(_ slots: [CGPoint], perRow: Int, open: Int?, sheetHeight: CGFloat,
                          side: CGFloat, cardExtra: CGFloat = expandedExtra) -> (slots: [CGPoint], extraHeight: CGFloat) {
        guard let open, slots.indices.contains(open) else { return (slots, 0) }
        let row = open / perRow
        // The sheet reaches this far past the open card's edge; a neighbour on
        // that side starts only (step - tile/2) past the open card's centre.
        let sheetReach = tileSize.width / 2 - sheetTuck + sheetWidth + 10
        let gap = max(0, sheetReach - (tileStep.width - tileSize.width / 2))
        let openBottom = max(tileSize.height + cardExtra, sheetHeight + 8)
        let drop = max(0, openBottom - tileSize.height + 6)
        let moved = slots.enumerated().map { index, slot -> CGPoint in
            let itsRow = index / perRow
            if itsRow == row {
                let onSheetSide = side > 0 ? index > open : index < open
                return CGPoint(x: slot.x + (onSheetSide ? side : -side) * gap / 2, y: slot.y)
            }
            return itsRow > row ? CGPoint(x: slot.x, y: slot.y + drop) : slot
        }
        return (moved, drop)
    }

    private func deckCluster(_ items: [MateInboxItem], active: MateInboxItem?, width: CGFloat) -> some View {
        let layout = Self.clusterSlots(count: items.count, width: width)
        let activeIndex = deckPhase.acceptsActions ? items.firstIndex { $0.id == active?.id } : nil
        // Slide the plan out toward the middle so it never leaves the screen.
        let side: CGFloat = activeIndex.map { layout.slots[$0].x > layout.size.width / 2 ? -1 : 1 } ?? 1
        let adjustingIndex = items.firstIndex { $0.id == adjustingID }
        let cardExtra = Self.expandedExtra + (adjustingIndex != nil && adjustingIndex == activeIndex ? Self.adjustExtra : 0)
        let open = Self.openSlots(layout.slots, perRow: layout.perRow, open: activeIndex,
                                  sheetHeight: planSheetHeight, side: side, cardExtra: cardExtra)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if let proposal = item.proposal {
                    let expanded = activeIndex == index
                    let grow = expanded ? cardExtra : 0
                    drawnTile(id: item.id, index: index, total: items.count, drawsOut: true) {
                        paperTile(item, proposal, index: index, expanded: expanded)
                            .frame(width: Self.tileSize.width, height: Self.tileSize.height + grow)
                            // The plan is part of the open card's own layer, drawn under it,
                            // so it can only slide out from behind the card, never cover it.
                            .background(alignment: side > 0 ? .topTrailing : .topLeading) {
                                if expanded {
                                    planSheet(proposal, id: item.id, mateName: item.mateName,
                                              tucked: side > 0 ? .leading : .trailing)
                                        .frame(width: Self.sheetWidth)
                                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { planSheetHeight = $0 }
                                        .offset(x: side * (Self.sheetWidth - Self.sheetTuck), y: 8)
                                        .transition(.offset(x: -side * (Self.sheetWidth - Self.sheetTuck))
                                            .combined(with: .opacity))
                                }
                            }
                    }
                    // The open card grows downward from where its top was.
                    .position(x: open.slots[index].x, y: open.slots[index].y + grow / 2)
                    .zIndex(expanded ? 20 : Double(index))
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height + open.extraHeight, alignment: .topLeading)
        .animation(motion(.spring(response: 0.34, dampingFraction: 0.84)), value: activeIndex)
        .animation(motion(.spring(response: 0.34, dampingFraction: 0.84)), value: adjustingID)
        .onChange(of: activeIndex) { previous, next in
            if next != nil, next != previous { TodayDeckSound.planOut.play() }
            else if next == nil, previous != nil { TodayDeckSound.planIn.play() }
        }
    }

    /// The plan sheet's line grid: every text line sits on a rule.
    private enum Notepad {
        static let pitch: CGFloat = 24
        static let fontSize: CGFloat = 13
        /// SF at 13pt lays lines out 16pt tall; spacing pads each line to one pitch.
        static let lineSpacing: CGFloat = pitch - 16
        static let top: CGFloat = 12
        /// The 13pt baseline sits 12.6pt below a line's top; the rule runs just under it.
        static let firstRule: CGFloat = top + 13.6
    }

    /// The plan, on a yellow lined sheet tucked behind the card you are looking at.
    private func planSheet(_ proposal: MateHeartbeatProposal, id: UUID, mateName: String,
                           tucked: HorizontalEdge) -> some View {
        // The tucked edge sits under the card; keep every word clear of it.
        let leadingTuck = tucked == .leading ? Self.sheetTuck : 0
        let trailingTuck = tucked == .trailing ? Self.sheetTuck : 0
        return VStack(alignment: .leading, spacing: 0) {
            notepadLabel(SetupLocalization.text("The plan"), icon: "sparkle")
            if let plan = proposal.plan, !plan.isEmpty {
                ForEach(plan.indices, id: \.self) { index in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1)")
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(DS.Colors.paperInk)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(companionManager.themeColor.opacity(0.2)))
                            .frame(height: 16)
                        notepadText(plan[index], color: DS.Colors.paperInk)
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                notepadText(proposal.prompt, color: DS.Colors.paperInk)
                    .lineLimit(6)
            }
            if let reads = proposal.reads, !reads.isEmpty {
                notepadLabel(SetupLocalization.text("It reads"), icon: nil)
                ForEach(reads.indices, id: \.self) { index in
                    notepadText(reads[index], color: DS.Colors.paperInk)
                }
            }
            notepadLabel(SetupLocalization.text("You’ll get"), icon: nil)
            let gets = proposal.deliverable ?? proposal.title
            notepadText(gets, color: DS.Colors.paperInk, weight: .semibold)
                .lineLimit(2)
                .padding(.horizontal, 10)
                .background {
                    // A quick pen loop around what you get, drawn outside the line grid.
                    PenLoop(seed: gets.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF })
                        .stroke(companionManager.themeColor.opacity(0.9),
                                style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        // notepadText pads its last line's spacing; circle the words only.
                        .padding(.bottom, Notepad.lineSpacing)
                        .padding(.vertical, -7)
                        .padding(.horizontal, -4)
                        .rotationEffect(.degrees(-2))
                        .accessibilityHidden(true)
                }
            notepadText(proposal.recurrence == nil
                        ? (proposal.minutes.map { SetupLocalization.format("About %lld min · results in %@’s chat", $0, mateName) }
                           ?? SetupLocalization.format("Results in %@’s chat", mateName))
                        : proposal.whyNow,
                        color: DS.Colors.paperInkSecondary)
            if let recurrence = proposal.recurrence {
                MateRecurringProposalControls(id: id, task: proposal.prompt, schedule: recurrence, mateName: mateName,
                    focus: $focusedControl,
                    confirm: { review in
                        guard let result = companionManager.confirmRecurringMateProposal(review) else { return false }
                        finish(result, proposalID: id)
                        return true
                    }, dismiss: { act(id, .skip) })
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 20 + leadingTuck)
        .padding(.trailing, 14 + trailingTuck)
        .padding(.top, Notepad.top)
        .padding(.bottom, 6)
        // The sheet is as tall as its plan, never the space it sits in.
        .fixedSize(horizontal: false, vertical: true)
        .background {
            // A yellow lined notepad page: blue rules and a margin line.
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(DS.Colors.notepad))
                var y = Notepad.firstRule
                while y < size.height - 4 {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)),
                                 with: .color(DS.Colors.notepadRule))
                    y += Notepad.pitch
                }
                context.fill(Path(CGRect(x: 11 + leadingTuck, y: 0, width: 1, height: size.height)),
                             with: .color(DS.Colors.notepadMargin))
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(DS.Colors.notepadEdge)
            }
        }
        .environment(\.dsInk, .paper)
        .shadow(color: .black.opacity(0.45), radius: 14, y: 8)
        .rotationEffect(.degrees(motionDisabled ? 0 : -1.2))
        .onHover { inside in trackPlanHover(.plan, id: id, inside: inside) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SetupLocalization.text("Plan"))
    }

    /// Body text on the notepad: each line exactly one rule pitch tall.
    private func notepadText(_ text: String, color: Color, weight: Font.Weight = .regular) -> some View {
        Text(text)
            .font(.system(size: Notepad.fontSize, weight: weight))
            .lineSpacing(Notepad.lineSpacing)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, Notepad.lineSpacing)
    }

    /// A small heading that takes one line of the notepad, its baseline on the rule.
    private func notepadLabel(_ title: String, icon: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 10, weight: .bold)) }
            Text(title).font(.system(size: 10, weight: .bold)).tracking(0.8).textCase(.uppercase)
        }
        .foregroundStyle(companionManager.themeColor)
        // 10pt bold: baseline 9.7pt below its top; drop it onto this line's rule.
        .padding(.top, 13.6 - 9.7 - 0.6)
        .frame(height: Notepad.pitch, alignment: .top)
    }

    private static let tilts: [Double] = [-2.2, 1.6, -1.1, 2.4, -1.7, 1.1, -2.6, 1.9]

    private func paperTile(_ item: MateInboxItem, _ proposal: MateHeartbeatProposal, index: Int,
                           expanded: Bool = false) -> some View {
        let selected = selectedID == item.id
        let focused = focusedID == item.id
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                toggleSelection(item.id)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        if let mate = companionManager.mates.first(where: { $0.id == item.mateID }) {
                            MateFaceView(mate: mate, size: 16).accessibilityHidden(true)
                        }
                        if let cadence = proposal.recurrence {
                            Label(proposalCadenceText(cadence, fallback: cadence.summary), systemImage: "repeat")
                        } else {
                            Text(proposal.effortLine ?? proposal.source ?? item.mateName)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(DS.Fonts.micro)
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(DS.Colors.paperStrip)

                    HStack(alignment: .top, spacing: 10) {
                        Text(proposal.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DS.Colors.paperInk)
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        TodayProposalSketch(proposal: proposal, ink: companionManager.themeColor)
                            .frame(width: 62, height: 54)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 11)

                    if let deliverable = proposal.deliverable, deliverable != proposal.title {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(deliverable).lineLimit(2)
                            Image(systemName: "arrow.up.right").font(DS.Glyph.small)
                        }
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(companionManager.themeColor)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                    }

                    // Grown on hover: why this, why now, under a torn-paper rule.
                    if expanded {
                        VStack(alignment: .leading, spacing: 8) {
                            TodayDashedRule()
                                .stroke(DS.Colors.paperRule, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .frame(height: 1)
                            Text(proposal.whyNow)
                                .font(.system(size: 13))
                                .foregroundStyle(DS.Colors.paperInkSecondary)
                                .lineLimit(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .transition(.opacity.combined(with: .offset(y: -8)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedControl, equals: .proposal(item.id))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(SetupLocalization.text("Shows the proposed plan"))

            if expanded, adjustingID == item.id {
                adjustBox(item.id)
                    .padding(.horizontal, 12)
                    .padding(.top, 14)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
            Spacer(minLength: 10)
            HStack(spacing: 6) {
                if proposal.recurrence != nil {
                    Button(SetupLocalization.text("Review schedule")) { pin(item.id) }
                        .dsCapsuleButtonStyle(.paper)
                } else {
                    Button(SetupLocalization.text("Approve")) { act(item.id, .approve) }
                        .dsCapsuleButtonStyle(.primary)
                    Button(SetupLocalization.text("Adjust")) { beginAdjust(item.id) }
                        .dsCapsuleButtonStyle(.paper)
                }
                Button(SetupLocalization.text("Dismiss")) { act(item.id, .skip) }
                    .dsCapsuleButtonStyle(.paperQuiet)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, minHeight: 178, alignment: .topLeading)
        .background { paperSurface(cornerRadius: 14) }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(focused ? DS.Colors.focusRing
                               : selected ? companionManager.themeColor.opacity(0.7) : .clear, lineWidth: 2)
        }
        .shadow(color: .black.opacity(0.45), radius: selected ? 16 : 9, y: selected ? 10 : 5)
        .rotationEffect(.degrees(selected || focused || motionDisabled ? 0 : Self.tilts[index % Self.tilts.count]))
        .scaleEffect(selected && !motionDisabled ? 1.03 : 1)
        // A click pulls the sheet taut: it stretches down, snaps back, settles.
        .keyframeAnimator(initialValue: CGSize(width: 1, height: 1), trigger: stretches[item.id] ?? 0) { content, scale in
            content.scaleEffect(x: scale.width, y: scale.height, anchor: .top)
        } keyframes: { _ in
            KeyframeTrack(\.height) {
                SpringKeyframe(motionDisabled ? 1 : 1.07, duration: 0.12, spring: .snappy)
                SpringKeyframe(motionDisabled ? 1 : 0.985, duration: 0.14, spring: .snappy)
                SpringKeyframe(1, duration: 0.28, spring: .bouncy)
            }
            KeyframeTrack(\.width) {
                SpringKeyframe(motionDisabled ? 1 : 0.975, duration: 0.12, spring: .snappy)
                SpringKeyframe(motionDisabled ? 1 : 1.01, duration: 0.14, spring: .snappy)
                SpringKeyframe(1, duration: 0.28, spring: .bouncy)
            }
        }
        .zIndex(selected ? 1 : 0)
        .animation(motion(.spring(response: 0.28, dampingFraction: 0.8)), value: selected)
        .animation(motion(.spring(response: 0.34, dampingFraction: 0.84)), value: expanded)
        .onHover { inside in hoverTile(item.id, inside: inside) }
    }

    private func toggleSelection(_ id: UUID) {
        stretch(id)
        hoverExit?.cancel()
        hoverExit = nil
        let nextSelection = pinnedID == id ? nil : id
        if nextSelection == nil { planHover = TodayPlanHover() }
        pinnedID = nextSelection
        selectedID = nextSelection
        feedback = nil
    }

    /// Adjust opens a box on the card itself: type the change, or hold Talk
    /// and say it. Either way the suggestion starts with that change.
    private func beginAdjust(_ id: UUID) {
        TodayDeckSound.adjust.play()
        stretch(id, sound: false)
        pin(id)
        adjustment = ""
        adjustingID = id
        companionManager.proposalAdjustmentID = id
        adjustmentFocused = true
    }

    private func endAdjust() {
        if companionManager.proposalAdjustmentID == adjustingID { companionManager.proposalAdjustmentID = nil }
        adjustingID = nil
        adjustment = ""
        adjustmentFocused = false
    }

    private func submitAdjust(_ id: UUID) {
        let change = adjustment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !change.isEmpty else { return }
        endAdjust()
        TodayDeckSound.approve.play()
        guard let result = companionManager.decideMateProposal(id: id, action: .approve, adjustment: change) else {
            feedback = SetupLocalization.text("Couldn’t update this suggestion.")
            return
        }
        finish(result, proposalID: id)
    }

    private func adjustBox(_ id: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(SetupLocalization.text("What would you like different?"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DS.Colors.paperInk)
                Spacer(minLength: 0)
                Button {
                    endAdjust()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(DS.Colors.paperShade))
                }
                .buttonStyle(.plain)
                .foregroundStyle(DS.Colors.paperInkSecondary)
                .accessibilityLabel(SetupLocalization.text("Close Adjust"))
            }
            TextField(SetupLocalization.text("Type it here"), text: $adjustment)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(DS.Colors.paperInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(companionManager.themeColor.opacity(0.6), lineWidth: 1.5))
                .focused($adjustmentFocused)
                .onSubmit { submitAdjust(id) }
                .onExitCommand { endAdjust() }
            Text(SetupLocalization.format("or hold %@ and tell me", companionManager.talkShortcutOption.displayText))
                .font(DS.Fonts.caption)
                .foregroundStyle(DS.Colors.paperInkSecondary)
        }
    }

    private func stretch(_ id: UUID, sound: Bool = true) {
        stretches[id, default: 0] += 1
        if sound { TodayDeckSound.stretch.play() }
    }

    private func pin(_ id: UUID) {
        hoverExit?.cancel()
        hoverExit = nil
        pinnedID = id
        selectedID = id
        feedback = nil
    }

    private func hoverTile(_ id: UUID, inside: Bool) {
        if standaloneCard, !deckPhase.acceptsActions { return }
        if inside, pinnedID == nil, focusedControl?.planID == nil { selectedID = id }
        if standaloneCard {
            trackPlanHover(.suggestion, id: id, inside: inside)
        } else {
            // Spread cards stay open until another is hovered; just remember
            // the pointer so losing focus never closes the card under it.
            planHover.update(.suggestion, id: id, inside: inside)
        }
    }

    static func isMouseEvent(_ event: NSEvent?) -> Bool {
        guard let type = event?.type else { return false }
        return [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
            .contains(type)
    }

    static let deckSpace = "todayDeck"

    /// The paper card the tiles pour out of when the deck spreads.
    private func deckSourceCard(count: Int) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Text(SetupLocalization.text("Today")).fontWeight(.semibold)
                Text("·").foregroundStyle(DS.Colors.paperInkSecondary)
                Text(deckStripDetail(count))
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                    .monospacedDigit()
            }
            .font(DS.Fonts.micro)
            .foregroundStyle(DS.Colors.paperInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(DS.Colors.paperStrip)
            VStack(spacing: 2) {
                Text(deckTitle(count))
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(DS.Colors.paperInk)
                Text(SetupLocalization.text("Hover one to see its plan."))
                    .font(DS.Fonts.caption)
                    .foregroundStyle(DS.Colors.paperInkSecondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
        }
        .frame(minWidth: 320)
        .fixedSize()
        .background { paperSurface(cornerRadius: 14) }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
        .onGeometryChange(for: CGPoint.self) { proxy in
            let frame = proxy.frame(in: .named(Self.deckSpace))
            return CGPoint(x: frame.midX, y: frame.midY)
        } action: { deckSource = $0 }
    }

    /// Flies a tile out of the source card to its slot, or holds it inside the card.
    private func drawnTile<Content: View>(id: UUID, index: Int, total: Int, drawsOut: Bool,
                                          @ViewBuilder content: () -> Content) -> some View {
        let drawn = !drawsOut || index < deckPhase.visibleCount(total: total)
        let interactive = drawn && (!drawsOut || deckPhase.acceptsActions)
        let slot = tileCenters[id]
        let tucked = slot.map { CGSize(width: deckSource.x - $0.x, height: deckSource.y - $0.y) }
            ?? CGSize(width: 0, height: -120)
        let spin = (index.isMultiple(of: 2) ? -1.0 : 1.0) * (6 + Double(index % 3) * 3)
        return content()
            .onGeometryChange(for: CGPoint.self) { proxy in
                let frame = proxy.frame(in: .named(Self.deckSpace))
                return CGPoint(x: frame.midX, y: frame.midY)
            } action: { tileCenters[id] = $0 }
            .scaleEffect(drawn ? 1 : 0.34)
            .rotationEffect(.degrees(drawn ? 0 : spin))
            .offset(drawn ? .zero : tucked)
            // Hidden under the source card until it is dealt; fade only without a slot yet.
            .opacity(drawn || slot != nil ? 1 : 0)
            .zIndex(drawn ? 0 : -1)
            .allowsHitTesting(interactive)
            .disabled(!interactive)
            .accessibilityHidden(!interactive)
            .animation(motion(drawn ? .spring(response: 0.52, dampingFraction: 0.74)
                                    : .easeIn(duration: 0.2)), value: drawn)
    }

    private func trackFocus(previous: FocusTarget?, focus: FocusTarget?, drawsOut: Bool) {
        if focusedID != dismissedFocusedPlan { dismissedFocusedPlan = nil }
        guard pinnedID == nil else { return }
        // A click that makes the panel key hands focus to the first card.
        // Opening it then would move the button that was just clicked.
        if previous == nil, Self.isMouseEvent(NSApp.currentEvent) { return }
        if let id = focus?.proposalID, id != dismissedFocusedPlan {
            selectedID = id
            hoverExit?.cancel()
            hoverExit = nil
        } else if drawsOut, let id = previous?.proposalID, selectedID == id {
            updatePlanRetraction(for: id)
        }
    }

    private func trackItems(_ ids: [UUID]) {
        if let pinnedID, !ids.contains(pinnedID) { self.pinnedID = nil }
        if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
    }

    private var contentDirection: LayoutDirection {
        SetupLocalization.isRightToLeft ? .rightToLeft : .leftToRight
    }

    private func resetGallery() {
        hoverExit?.cancel()
        deckMotion?.cancel()
        deckPhase = .stack
        showsAll = false
        planHover = TodayPlanHover()
        pinnedID = nil
        selectedID = nil
        focusedControl = nil
        pendingDeckFocus = nil
        dismissedFocusedPlan = nil
    }

    private func suggestionCount(_ count: Int) -> String {
        count == 1 ? SetupLocalization.text("1 suggestion") : SetupLocalization.format("%lld suggestions", count)
    }

    private var motionDisabled: Bool { reducesMotion || notchUsage.reducesMotion }

    private func motion(_ animation: Animation) -> Animation? {
        motionDisabled ? nil : animation
    }

    private func trackPlanHover(_ region: TodayPlanHover.Region, id: UUID, inside: Bool) {
        planHover.update(region, id: id, inside: inside)
        updatePlanRetraction(for: id)
    }

    private func updatePlanRetraction(for id: UUID) {
        guard selectedID == id, pinnedID == nil else { return }
        hoverExit?.cancel()
        hoverExit = nil
        guard !planHover.keepsPlanOpen(id, keyboardPlanID: focusedControl?.planID) else { return }
        hoverExit = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            hoverExit = nil
            guard selectedID == id, pinnedID == nil,
                  !planHover.keepsPlanOpen(id, keyboardPlanID: focusedControl?.planID) else { return }
            selectedID = planHover.suggestionID ?? (focusedID == dismissedFocusedPlan ? nil : focusedID)
        }
    }

    /// Shown on the hero card until a mate proposes something real.
    /// No generic stand-ins: while a mate looks, say what it is reading; when
    /// nothing came back, offer to look again.
    private var lookingCard: some View {
        let looking = heartbeats.runningMateID != nil
        let mateName = activeMates.first { $0.id == heartbeats.runningMateID }?.name ?? defaultMate?.name ?? "Your mate"
        return VStack(spacing: 10) {
            if looking {
                ProgressView().controlSize(.small).tint(DS.Colors.paperInkSecondary)
            } else {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(DS.Colors.paperInkSecondary)
            }
            Text(looking ? SetupLocalization.format("%@ is finding things to do for you", mateName)
                 : SetupLocalization.text("Nothing new yet"))
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(DS.Colors.paperInk)
            Text(looking
                 ? SetupLocalization.text("Looking at what you have open, what it remembers and what you asked lately.")
                 : SetupLocalization.text("Press Refresh and your mate looks at what you have open, what it remembers and what you asked lately."))
                .font(DS.Fonts.bodyLarge)
                .foregroundStyle(DS.Colors.paperInkSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("notch-today-looking")
    }

    private var exampleSuggestion: some View {
        let example = Self.example
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(example.title)
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(DS.Colors.paperInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(example.source ?? "")
                        .font(DS.Fonts.caption)
                        .foregroundStyle(DS.Colors.paperInkSecondary)
                    if let deliverable = example.deliverable {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(deliverable)
                            Image(systemName: "arrow.up.right").font(DS.Glyph.small)
                        }
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(companionManager.themeColor)
                    }
                }
                Spacer(minLength: 0)
                TodayProposalSketch(proposal: example, ink: companionManager.themeColor)
                    .frame(width: 72, height: 62)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array((example.plan ?? []).enumerated()), id: \.offset) { index, step in
                    PlanStepRow(number: index + 1, text: step, ink: DS.Colors.paperInk,
                                badge: companionManager.themeColor)
                }
            }
            Text(SetupLocalization.text("Your mates suggest work like this after their check-ins."))
                .font(DS.Fonts.caption)
                .foregroundStyle(DS.Colors.paperInkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(SetupLocalization.format("Example suggestion: %@", example.title))
        .accessibilityIdentifier("notch-today-example")
    }

    private static let example = MateHeartbeatProposal(
        id: UUID(), title: SetupLocalization.text("Prepare for your project kickoff"),
        whyNow: SetupLocalization.text("A project kickoff is on the calendar this afternoon."),
        prompt: SetupLocalization.text("Draft a short meeting brief with the agenda, open questions, and decisions to make."),
        needsApproval: nil, createdAt: .distantPast, expiresAt: .distantFuture,
        deliverable: SetupLocalization.text("A one-page meeting brief in HeyMate chat"),
        source: SetupLocalization.text("Calendar · Sample event"),
        plan: [
            SetupLocalization.text("Review the event agenda and linked notes."),
            SetupLocalization.text("Pull out open questions and decisions."),
            SetupLocalization.text("Draft a brief you can use during the call.")
        ]
    )

    private func drawGallery(from visible: Int, to total: Int) {
        if total > visible { TodayDeckSound.deal.play() }
        deckMotion?.cancel()
        guard !motionDisabled else {
            if deckPhase == .gallery, let focus = pendingDeckFocus {
                focusedControl = focus
                pendingDeckFocus = nil
            }
            deckPhase = .gallery
            return
        }
        deckPhase = .drawing(visible)
        // Deal a normal inbox one card at a time; batch long ones so they open promptly.
        let counts = total - visible <= 12
            ? Array((visible + 1)...max(visible + 1, total)).filter { $0 <= total }
            : TodayDeckPhase.drawCounts(from: visible, to: total)
        deckMotion = Task { @MainActor in
            // Let the panel start opening and the slots lay out before dealing.
            try? await Task.sleep(for: .milliseconds(160))
            for count in counts {
                guard !Task.isCancelled else { return }
                deckPhase = .drawing(count)
                try? await Task.sleep(for: .milliseconds(85))
            }
            guard !Task.isCancelled else { return }
            deckPhase = .gallery
        }
    }

    private func retractGallery(tileCount: Int) {
        TodayDeckSound.stack.play()
        endAdjust()
        guard deckPhase.acceptsActions else { return }
        let visibleCount = deckPhase.visibleCount(total: tileCount)
        hoverExit?.cancel()
        hoverExit = nil
        planHover = TodayPlanHover()
        deckMotion?.cancel()
        pendingDeckFocus = focusedControl == nil ? nil : .showSuggestions
        pinnedID = nil
        selectedID = nil
        focusedControl = nil
        dismissedFocusedPlan = nil
        guard !motionDisabled else {
            deckPhase = .stack
            showsAll = false
            return
        }
        deckPhase = .retracting(visibleCount)
        deckMotion = Task { @MainActor in
            for count in TodayDeckPhase.retractCounts(from: visibleCount) {
                deckPhase = .retracting(count)
                try? await Task.sleep(for: .milliseconds(45))
                guard !Task.isCancelled else { return }
            }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            deckPhase = .stack
            showsAll = false
        }
    }

    private func proposalTiles(_ items: [MateInboxItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                if let proposal = item.proposal {
                    proposalButton(item, proposal)
                }
            }
        }
        .onChange(of: focusedControl) { previous, focus in
            trackFocus(previous: previous, focus: focus, drawsOut: false)
        }
        .onChange(of: items.map(\.id)) { _, ids in trackItems(ids) }
    }

    private func proposalList(_ items: [MateInboxItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            proposalTiles(items)
            if let item = items.first(where: { $0.id == selectedID }), let proposal = item.proposal {
                proposalDetails(proposal, id: item.id, mateName: item.mateName).id(item.id)
            }
            if let feedback {
                Text(feedback).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
            }
        }
    }

    private func proposalButton(_ item: MateInboxItem, _ proposal: MateHeartbeatProposal) -> some View {
        let selected = selectedID == item.id
        return Button {
            toggleSelection(item.id)
        } label: {
            HStack(spacing: 8) {
                if let mate = companionManager.mates.first(where: { $0.id == item.mateID }) {
                    MateFaceView(mate: mate, size: 28).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(proposal.deliverable ?? proposal.title)
                        .font(DS.Fonts.control)
                        .foregroundStyle(DS.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(item.mateName)
                        .font(DS.Fonts.caption)
                        .foregroundStyle(DS.Colors.textSecondary)
                    if let cadence = proposal.recurrence {
                        Label(proposalCadenceText(cadence, fallback: cadence.summary),
                              systemImage: "repeat")
                            .font(DS.Fonts.micro)
                            .foregroundStyle(DS.Colors.textSecondary)
                    } else if let source = proposal.source {
                        Text(source)
                            .font(DS.Fonts.micro)
                            .foregroundStyle(DS.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                TodayProposalSketch(proposal: proposal, ink: companionManager.themeColor)
                    .frame(width: 44, height: 36)
                    .accessibilityHidden(true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DS.Colors.surface2, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(focusedID == item.id ? DS.Colors.focusRing
                                  : selected ? companionManager.themeColor.opacity(0.55) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedControl, equals: .proposal(item.id))
        .onHover { inside in hoverTile(item.id, inside: inside) }
        .accessibilityAddTraits(selectedID == item.id ? .isSelected : [])
        .accessibilityHint(SetupLocalization.text("Shows the proposed plan"))
    }

    private func proposalDetails(_ proposal: MateHeartbeatProposal, id: UUID, mateName: String, isExample: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                DSSectionLabel(title: SetupLocalization.text("You’ll get"))
                if standaloneCard && !isExample {
                    Spacer()
                    Button {
                        hoverExit?.cancel()
                        hoverExit = nil
                        planHover = TodayPlanHover()
                        pinnedID = nil
                        selectedID = nil
                        dismissedFocusedPlan = id
                        focusedControl = .proposal(id)
                    } label: {
                        Image(systemName: "xmark").font(DS.Glyph.small).dsIconHitArea(22)
                    }
                    .buttonStyle(.plain)
                    .focused($focusedControl, equals: .closePlan(id))
                    .accessibilityLabel(SetupLocalization.text("Close plan"))
                }
            }
            Text(proposal.deliverable ?? proposal.title)
                .font(standaloneCard ? .system(size: 14, weight: .semibold, design: .rounded)
                      : DS.Fonts.control.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(standaloneCard ? 8 : 0)
                .overlay {
                    if standaloneCard {
                        // A loose pen circle around what you get.
                        Capsule(style: .continuous)
                            .stroke(companionManager.themeColor, lineWidth: 1.6)
                            .rotationEffect(.degrees(-1.2))
                            .accessibilityHidden(true)
                    }
                }
            if proposal.recurrence == nil {
                Label(SetupLocalization.format("Results in %@’s chat", mateName), systemImage: "bubble.left")
                    .foregroundStyle(DS.Colors.textSecondary)
            }
            DSSectionLabel(title: SetupLocalization.text("Why now"))
            Text(proposal.whyNow).foregroundStyle(DS.Colors.textSecondary)
            if let source = proposal.source {
                Label(source, systemImage: "link").foregroundStyle(DS.Colors.textSecondary)
            }
            DSSectionLabel(title: SetupLocalization.text("Plan"))
            if let plan = proposal.plan {
                ForEach(plan.indices, id: \.self) { index in
                    PlanStepRow(number: index + 1, text: plan[index], ink: DS.Colors.textPrimary,
                                badge: companionManager.themeColor)
                }
                if proposal.recurrence == nil {
                    DisclosureGroup(SetupLocalization.text("Task instructions")) {
                        Text(proposal.prompt).foregroundStyle(DS.Colors.textSecondary).textSelection(.enabled)
                    }
                    .disclosureGroupStyle(.ds)
                    .focused($focusedControl, equals: .taskInstructions(id))
                }
            } else if proposal.recurrence == nil {
                Text(proposal.prompt).foregroundStyle(DS.Colors.textSecondary).textSelection(.enabled)
            }
            if let approval = proposal.needsApproval {
                Label(approval, systemImage: "hand.raised").foregroundStyle(DS.Colors.textSecondary)
            }
            if let recurrence = proposal.recurrence {
                MateRecurringProposalControls(id: id, task: proposal.prompt, schedule: recurrence, mateName: mateName,
                    focus: standaloneCard ? $focusedControl : nil,
                    confirm: { review in
                        guard let result = companionManager.confirmRecurringMateProposal(review) else { return false }
                        finish(result, proposalID: id)
                        return true
                    }, dismiss: { act(id, .skip) })
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { proposalActions(id) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { proposalActions(id) }
                }
                .disabled(isExample)
            }
        }
        .font(DS.Fonts.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(standaloneCard ? 14 : 10)
        .background {
            if standaloneCard {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(DS.Colors.surface1)
                    .overlay(alignment: .top) {
                        Rectangle().fill(companionManager.themeColor).frame(height: 3)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.08))
                    }
            } else {
                RoundedRectangle(cornerRadius: 10).fill(DS.Colors.surface2)
            }
        }
    }

    @ViewBuilder
    private func proposalActions(_ id: UUID) -> some View {
        Button(SetupLocalization.text("Approve")) { act(id, .approve) }.dsCapsuleButtonStyle(.primary)
            .focused($focusedControl, equals: .planAction(id, .approve))
        Button(SetupLocalization.text("Adjust")) { beginAdjust(id) }.dsCapsuleButtonStyle(.secondary)
            .focused($focusedControl, equals: .planAction(id, .adjust))
        Button(SetupLocalization.text("Dismiss")) { act(id, .skip) }.dsCapsuleButtonStyle(.quiet)
            .focused($focusedControl, equals: .planAction(id, .skip))
    }

    private func act(_ id: UUID, _ action: MateHeartbeatAction) {
        switch action {
        case .approve: TodayDeckSound.approve.play()
        case .adjust: TodayDeckSound.adjust.play()
        case .skip: TodayDeckSound.dismiss.play()
        }
        if adjustingID == id { endAdjust() }
        guard let result = companionManager.decideMateProposal(id: id, action: action) else {
            feedback = SetupLocalization.text("Couldn’t update this suggestion.")
            return
        }
        finish(result, proposalID: id)
    }

    private func finish(_ result: CompanionManager.ProposalActionResult, proposalID: UUID) {
        if standaloneCard, focusedControl?.proposalID == proposalID {
            focusedControl = proposals.isEmpty ? nil : .retractSuggestions
        }
        hoverExit?.cancel()
        hoverExit = nil
        planHover = TodayPlanHover()
        selectedID = nil
        pinnedID = nil
        feedback = result.receipt
    }
}

/// One numbered step of a suggestion's plan.
private struct PlanStepRow: View {
    let number: Int
    let text: String
    let ink: Color
    let badge: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(DS.Fonts.micro)
                .monospacedDigit()
                .foregroundStyle(ink)
                .frame(width: 18, height: 18)
                .background(Circle().fill(badge.opacity(0.22)))
                .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] }
            Text(text)
                .font(DS.Fonts.caption)
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Draw the promised output. Recurrence gets its own mark so it works with any output.
struct TodayProposalSketch: View {
    let proposal: MateHeartbeatProposal
    let ink: Color

    private enum Subject {
        case chart, checklist, comparison, message, document

        init(_ text: String) {
            let words = Set(text.lowercased().split { !$0.isLetter })
            if !words.isDisjoint(with: ["chart", "graph", "dashboard", "trend"]) { self = .chart }
            else if !words.isDisjoint(with: ["versus", "vs", "comparison", "compare"]) { self = .comparison }
            else if !words.isDisjoint(with: ["email", "reply", "replies", "message"]) { self = .message }
            else if !words.isDisjoint(with: ["checklist", "list", "listings", "steps"]) { self = .checklist }
            else { self = .document }
        }
    }

    var body: some View {
        Canvas { context, size in
            let repeats = proposal.recurrence != nil
            let subject = Subject(proposal.deliverable ?? proposal.title)
            let width = size.width * (repeats ? 0.76 : 0.9)
            let height = size.height * 0.82
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: size.width * 0.04 + width * x, y: size.height * 0.09 + height * y)
            }
            var outline = Path()
            var strokes = Path()
            switch subject {
            case .chart:
                outline.addLines([point(0.09, 0.17), point(0.91, 0.12), point(0.89, 0.83),
                                  point(0.12, 0.87), point(0.09, 0.17)])
                strokes.addLines([point(0.20, 0.70), point(0.37, 0.54), point(0.50, 0.60),
                                  point(0.66, 0.38), point(0.81, 0.31)])
                strokes.addLines([point(0.69, 0.29), point(0.81, 0.31), point(0.77, 0.44)])
            case .checklist:
                outline.addLines([point(0.19, 0.12), point(0.83, 0.16), point(0.80, 0.89),
                                  point(0.22, 0.87), point(0.19, 0.12)])
                for y in [0.31, 0.50, 0.69] {
                    strokes.addLines([point(0.29, y), point(0.34, y + 0.05), point(0.42, y - 0.04)])
                    strokes.addLines([point(0.50, y), point(0.71, y - 0.01)])
                }
            case .comparison:
                outline.addLines([point(0.08, 0.20), point(0.40, 0.14), point(0.42, 0.71),
                                  point(0.10, 0.76), point(0.08, 0.20)])
                outline.addLines([point(0.56, 0.29), point(0.90, 0.31), point(0.88, 0.87),
                                  point(0.56, 0.82), point(0.56, 0.29)])
                strokes.addLines([point(0.16, 0.42), point(0.32, 0.39)])
                strokes.addLines([point(0.63, 0.52), point(0.81, 0.53)])
                strokes.addLines([point(0.63, 0.65), point(0.76, 0.66)])
            case .message:
                outline.addLines([point(0.09, 0.26), point(0.91, 0.22), point(0.86, 0.78),
                                  point(0.13, 0.82), point(0.09, 0.26)])
                strokes.move(to: point(0.10, 0.28))
                strokes.addQuadCurve(to: point(0.50, 0.58), control: point(0.39, 0.53))
                strokes.addLine(to: point(0.89, 0.25))
            case .document:
                outline.addLines([point(0.20, 0.87), point(0.22, 0.12), point(0.66, 0.10),
                                  point(0.79, 0.26), point(0.77, 0.85), point(0.20, 0.87)])
                strokes.addLines([point(0.66, 0.10), point(0.65, 0.30), point(0.79, 0.26)])
                strokes.addLines([point(0.32, 0.45), point(0.66, 0.43)])
                strokes.addLines([point(0.32, 0.58), point(0.62, 0.59)])
                strokes.addLines([point(0.32, 0.71), point(0.54, 0.70)])
            }
            let style = StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round)
            context.fill(outline, with: .color(ink.opacity(0.12)))
            context.stroke(outline, with: .color(ink.opacity(0.8)), style: style)
            context.stroke(strokes, with: .color(ink), style: style)
            if repeats {
                let symbol = Text(Image(systemName: "repeat"))
                    .font(.system(size: size.height * 0.24, weight: .semibold))
                    .foregroundStyle(ink)
                context.draw(symbol, at: CGPoint(x: size.width * 0.86, y: size.height * 0.81))
            }
        }
    }
}

struct MateProposalRow: View {
    let item: MateInboxItem
    let proposal: MateHeartbeatProposal
    var tilt: Double = 0
    let act: (MateHeartbeatAction) -> Bool
    let confirmSchedule: (MateProposalScheduleReview) -> Bool
    @State private var actionError: String?
    @State private var showsInstructions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaperStrip(status: item.mateName, detail: "· Proposes") {
                Text(proposal.createdAt.formatted(date: .omitted, time: .shortened))
                    .font(DS.Fonts.micro).foregroundStyle(DS.Colors.paperInkSecondary)
                Button {
                    MateSettingsRouter.shared.open(mateID: item.mateID, section: .proactive)
                } label: {
                    Image(systemName: "gearshape").font(DS.Glyph.small).foregroundStyle(DS.Colors.paperInkSecondary)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Check-in settings for \(item.mateName)")
                .accessibilityLabel("Check-in settings for \(item.mateName)")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(proposal.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(DS.Colors.paperInk)
                    .fixedSize(horizontal: false, vertical: true)
                if let deliverable = proposal.deliverable, deliverable != proposal.title {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(deliverable)
                        Image(systemName: "arrow.up.right").font(DS.Glyph.small)
                    }
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(DS.Colors.accent)
                }
                Text(proposal.whyNow).font(DS.Fonts.caption).foregroundStyle(DS.Colors.paperInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let needsApproval = proposal.needsApproval {
                    Label(needsApproval, systemImage: "hand.raised")
                        .font(DS.Fonts.caption).foregroundStyle(DS.Colors.paperInkSecondary)
                }
                DisclosureGroup(isExpanded: $showsInstructions) {
                    Text(proposal.prompt).font(DS.Fonts.caption).foregroundStyle(DS.Colors.paperInk)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                } label: {
                    Text("Task instructions").font(DS.Fonts.caption).foregroundStyle(DS.Colors.paperInkSecondary)
                }
                .disclosureGroupStyle(.ds)
                if let recurrence = proposal.recurrence {
                    MateRecurringProposalControls(id: item.id, task: proposal.prompt, schedule: recurrence, mateName: item.mateName,
                        confirm: confirmSchedule, dismiss: { actionError = act(.skip) ? nil : "Couldn’t dismiss this proposal." })
                } else {
                    HStack(spacing: 6) {
                        if item.isQueuedProposal {
                            Label("Queued until \(item.mateName) is free", systemImage: "clock")
                                .font(DS.Fonts.caption)
                                .foregroundStyle(DS.Colors.paperInkSecondary)
                            Spacer()
                            Button("Cancel") {
                                actionError = act(.skip) ? nil : "Couldn’t cancel this proposal. Try again."
                            }
                            .dsCapsuleButtonStyle(.quiet)
                        } else {
                            Button("Approve") {
                                actionError = act(.approve) ? nil : "Couldn’t approve this proposal. Try again."
                            }
                            .dsCapsuleButtonStyle(.primary)
                            Button("Adjust") { actionError = act(.adjust) ? nil : "Couldn’t open a draft for this proposal. Try again." }
                                .dsCapsuleButtonStyle(.secondary)
                            Spacer(minLength: 0)
                            Button("Skip") { actionError = act(.skip) ? nil : "Couldn’t skip this proposal. Try again." }
                                .dsCapsuleButtonStyle(.quiet)
                        }
                    }
                    .padding(.top, 2)
                }
                if let actionError {
                    Text(actionError)
                        .font(DS.Fonts.caption).foregroundStyle(DS.Colors.destructive)
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard(cornerRadius: 14, tilt: tilt)
        .padding(.vertical, 3)
    }
}

private struct MateRecurringProposalControls: View {
    typealias FocusTarget = NotchTodayProposals.FocusTarget
    let mateName: String
    let confirm: (MateProposalScheduleReview) -> Bool
    let dismiss: () -> Void
    private let focus: FocusState<FocusTarget?>.Binding?
    @State private var review: MateProposalScheduleReview
    @State private var taskDraft = ""
    @State private var cadenceDraft = ""
    @State private var isEditing = false
    @State private var feedback: String?
    @Environment(\.dsInk) private var ink

    init(id: UUID, task: String, schedule: RoutineSchedule, mateName: String,
         focus: FocusState<FocusTarget?>.Binding? = nil,
         confirm: @escaping (MateProposalScheduleReview) -> Bool, dismiss: @escaping () -> Void) {
        self.mateName = mateName
        self.confirm = confirm
        self.dismiss = dismiss
        self.focus = focus
        _review = State(initialValue: .init(proposalID: id, task: task, schedule: schedule, now: Date(), calendar: .current))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isEditing {
                focused(.task) {
                    TextField(SetupLocalization.text("Task"), text: $taskDraft, axis: .vertical).lineLimit(2...5)
                }
                focused(.cadence) { TextField(SetupLocalization.text("Cadence"), text: $cadenceDraft) }
                HStack {
                    focused(.review) {
                        Button(SetupLocalization.text("Review changes"), action: reviewChanges).dsCapsuleButtonStyle(.primary)
                    }
                    focused(.cancel) {
                        Button(SetupLocalization.text("Cancel")) {
                            isEditing = false
                            feedback = nil
                            focus?.wrappedValue = .recurring(review.proposalID, .adjust)
                        }.dsCapsuleButtonStyle(.quiet)
                    }
                }
            } else {
                Label(proposalCadenceText(review.schedule, fallback: review.schedule.summary),
                      systemImage: "repeat")
                Text(SetupLocalization.format("First run %@", review.firstRunLabel(locale: SetupLocalization.locale())))
                Text(SetupLocalization.format("Results in %@’s chat", mateName))
                focused(.instructions) {
                    DisclosureGroup(SetupLocalization.text("Scheduled task")) {
                        Text(review.task).textSelection(.enabled)
                    }.disclosureGroupStyle(.ds)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { actions }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { actions }
                }
            }
            if let feedback { Text(feedback).foregroundStyle(DS.Colors.warningText) }
        }
        .font(DS.Fonts.caption)
        .foregroundStyle(ink.secondary)
    }

    private var actions: some View {
        Group {
            focused(.schedule) {
                Button(SetupLocalization.text("Schedule routine"), action: schedule).dsCapsuleButtonStyle(.primary)
            }
            focused(.adjust) {
                Button(SetupLocalization.text("Adjust")) {
                    taskDraft = review.task
                    cadenceDraft = proposalCadenceText(review.schedule, fallback: review.schedule.instructionPhrase)
                    feedback = nil
                    isEditing = true
                    focus?.wrappedValue = .recurring(review.proposalID, .task)
                }.dsCapsuleButtonStyle(.secondary)
            }
            focused(.dismiss) {
                Button(SetupLocalization.text("Dismiss"), action: dismiss).dsCapsuleButtonStyle(.quiet)
            }
        }
    }

    @ViewBuilder
    private func focused<Content: View>(_ field: FocusTarget.RecurringField,
                                        @ViewBuilder content: () -> Content) -> some View {
        if let focus {
            content().focused(focus, equals: .recurring(review.proposalID, field))
        } else {
            content()
        }
    }

    private func reviewChanges() {
        let task = taskDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty, task.count <= MateHeartbeatParser.promptLimit else {
            feedback = SetupLocalization.format("Enter a task of up to %lld characters.", MateHeartbeatParser.promptLimit)
            return
        }
        guard let cadence = RoutinePhraseParser.scheduleOnly(cadenceDraft) else {
            feedback = SetupLocalization.text(RoutinePhraseParser.invalidScheduleMessage)
            return
        }
        review = .init(proposalID: review.proposalID, task: task, schedule: cadence, now: Date(), calendar: .current)
        isEditing = false
        feedback = nil
        focus?.wrappedValue = .recurring(review.proposalID, .schedule)
    }

    private func schedule() {
        let now = Date()
        let calendar = Calendar.current
        if now >= review.firstRunAt || calendar.timeZone.identifier != review.timeZoneIdentifier {
            review = .init(proposalID: review.proposalID, task: review.task, schedule: review.schedule, now: now, calendar: calendar)
            feedback = SetupLocalization.text("The first run changed. Review it before scheduling.")
            return
        }
        feedback = confirm(review) ? nil : SetupLocalization.text("Couldn’t finish this decision. Check your routines before retrying.")
    }
}

/// A loop drawn in one quick pen stroke: it wobbles, starts a little inside
/// the line and runs past where it began, the way a hand circles a word.
/// The seed keeps the same wobble for the same text, so it never jitters.
struct PenLoop: Shape {
    var seed: Int

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let rx = rect.width / 2, ry = rect.height / 2
        let phase = Double(seed % 360) * .pi / 180
        let start = -0.62 * .pi                 // begin up and to the left
        let sweep = 2.16 * .pi                  // a bit more than once round
        let steps = 120
        // A squarer loop than an ellipse (exponent below 1), so it holds a
        // block of text without the words poking out at the ends.
        func bend(_ value: Double) -> Double { (value < 0 ? -1 : 1) * pow(abs(value), 0.62) }
        var path = Path()
        for step in 0...steps {
            let progress = Double(step) / Double(steps)
            let angle = start + sweep * progress
            // Small, slow wobble plus a gentle spiral so the ends don't meet.
            let wobble = 1 + 0.025 * sin(3 * angle + phase) + 0.015 * sin(5 * angle + 2 * phase)
            let spiral = 0.97 + 0.07 * progress
            let point = CGPoint(x: center.x + rx * wobble * spiral * bend(cos(angle)),
                                y: center.y + ry * (wobble + 0.04 * cos(angle + phase)) * spiral * bend(sin(angle)))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// A horizontal rule across the middle of its frame, for dashed dividers.
struct TodayDashedRule: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// The thin dark tray the notch home's cards sit in.
struct NotchCardTray: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 23, style: .continuous).fill(Color.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
    }
}

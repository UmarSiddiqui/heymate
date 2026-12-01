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
    @State private var hoverExit: Task<Void, Never>?
    @State private var deckPhase = TodayDeckPhase.stack
    @State private var showsAll = false
    @State private var deckMotion: Task<Void, Never>?
    /// Where tiles fly out of (the "N things" card) and where each lands.
    @State private var deckSource = CGPoint.zero
    @State private var tileCenters: [UUID: CGPoint] = [:]
    @State private var detailRetraction: Task<Void, Never>?
    @State private var lastProposalExpiry = Date.distantPast
    @AppStorage(TodayStarterIdeas.Dismissed.key) private var dismissedStarters = TodayStarterIdeas.Dismissed()
    @AppStorage(TodayStarterIdeas.roundKey) private var starterRound = 0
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

    /// With nothing proposed, the notch home deals starter ideas instead of an empty card.
    private var showsStarters: Bool {
        standaloneCard && proposals.isEmpty && companionManager.hasCompletedOnboarding && !activeMates.isEmpty
    }

    private var deckItems: [MateInboxItem] {
        guard showsStarters else { return proposals }
        let mate = defaultMate ?? activeMates[0]
        return TodayStarterIdeas.items(mateID: mate.id, mateName: mate.name,
                                       hidden: dismissedStarters.ids, round: starterRound)
    }

    private var defaultMate: Mate? {
        activeMates.first { $0.id == companionManager.mateDirectory.defaultMateID } ?? activeMates.first
    }

    private func isStarter(_ id: UUID) -> Bool { TodayStarterIdeas.contains(id) }

    private func deckStripDetail(_ count: Int) -> String {
        if showsStarters { return SetupLocalization.text("Starters") }
        return count == 0 ? SetupLocalization.text("Example") : SetupLocalization.format("%lld waiting", count)
    }

    /// Starters are a fallback, so say so: mates are still looking, or found nothing new.
    private var starterNote: String {
        heartbeats.runningMateID != nil
            ? SetupLocalization.text("Your mates are looking for something new. These are starters.")
            : SetupLocalization.text("Nothing new from your mates yet. These are starters.")
    }

    private func deckTitle(_ count: Int) -> String {
        if showsStarters {
            return count == 1 ? SetupLocalization.text("1 thing I can do for you")
                : SetupLocalization.format("%lld things I can do for you", count)
        }
        return count == 1 ? SetupLocalization.text("1 thing your mates can do today")
            : SetupLocalization.format("%lld things your mates can do today", count)
    }

    private var checkInStatus: String {
        let mate = activeMates.first { $0.id == heartbeats.runningMateID }
            ?? activeMates.first { $0.id == lastRequestedMateID }
            ?? activeMates.max {
                (heartbeats.mate($0.id).lastRunAt ?? .distantPast) < (heartbeats.mate($1.id).lastRunAt ?? .distantPast)
            }
        if let mate, let status = heartbeats.mate(mate.id).lastStatus {
            let currentStatus = status == "Checking in" && heartbeats.runningMateID != mate.id
                ? "Last check-in was interrupted." : status
            return SetupLocalization.format("%@ · %@", mate.name, SetupLocalization.text(currentStatus))
        }
        return SetupLocalization.text(activeMates.contains(where: { companionManager.isHeartbeatEnabled(for: $0) })
            ? "No check-ins yet."
            : "Automatic check-ins are off.")
    }

    /// Refresh deals a new set of starters straight away, then asks a mate for
    /// fresh suggestions in the background. The chevron keeps per-mate check-ins.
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
        .help(SetupLocalization.text("Deals new ideas now and asks your mate for fresh suggestions, using one turn on your plan."))
        .accessibilityIdentifier("notch-today-check-in")
    }

    private func refreshToday() {
        feedback = nil
        checkInNotice = nil
        if showsStarters {
            let spread = deckPhase.showsGallery
            hoverExit?.cancel()
            hoverExit = nil
            planHover = TodayPlanHover()
            pinnedID = nil
            selectedID = nil
            if focusedControl?.proposalID != nil { focusedControl = nil }
            withAnimation(motion(.easeOut(duration: 0.22))) { starterRound &+= 1 }
            if spread { drawGallery(from: 0, to: deckItems.count) }
        }
        // A check-in already running will land its suggestions; don't queue another.
        guard heartbeats.runningMateID == nil else { return }
        let order = (defaultMate.map { [$0] } ?? []) + activeMates.filter { $0.id != defaultMate?.id }
        var notice: String?
        for mate in order {
            notice = companionManager.runMateHeartbeatNow(mateID: mate.id)
            if notice == nil { lastRequestedMateID = mate.id; return }
        }
        // Starters already changed, so only say why when there was nothing new to show.
        if !showsStarters { checkInNotice = notice }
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
                VStack(spacing: 10) {
                    heroCard(available)
                    heroStatus(available)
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
                Text(SetupLocalization.text("Today")).fontWeight(.semibold)
                Text("·").foregroundStyle(DS.Colors.paperInkSecondary)
                Text(deckStripDetail(count))
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                    .monospacedDigit()
            }
            .font(DS.Fonts.caption)
            .foregroundStyle(DS.Colors.paperInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(DS.Colors.paperStrip)

            if preview.isEmpty {
                ScrollView(showsIndicators: false) { exampleSuggestion.padding(18) }
            } else {
                HStack(alignment: .center, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(deckTitle(count))
                            .font(.system(size: 21, weight: .bold, design: .rounded))
                            .foregroundStyle(DS.Colors.paperInk)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(showsStarters ? starterNote : SetupLocalization.text("Choose what they take on."))
                            .font(DS.Fonts.bodyLarge)
                            .foregroundStyle(DS.Colors.paperInkSecondary)
                        mateFaces(preview).padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    fannedStack(preview)
                        .frame(width: 236, height: 150)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 22)
                .frame(maxHeight: .infinity)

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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { paperSurface(cornerRadius: 18) }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 23, style: .continuous).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 23, style: .continuous).strokeBorder(Color.white.opacity(0.09)))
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

    private func fannedStack(_ items: [MateInboxItem]) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated().reversed()), id: \.element.id) { index, item in
                if let proposal = item.proposal {
                    let depth = CGFloat(index)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 5) {
                            if let mate = companionManager.mates.first(where: { $0.id == item.mateID }) {
                                MateFaceView(mate: mate, size: 14)
                            }
                            Text(item.mateName.uppercased())
                                .font(DS.Fonts.micro)
                                .tracking(0.6)
                                .foregroundStyle(DS.Colors.paperInkSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                        .background(DS.Colors.paperStrip)
                        Text(proposal.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DS.Colors.paperInk)
                            .lineLimit(4)
                            .padding(10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(width: 210, height: 128)
                    .background(index == 0 ? Color.white : DS.Colors.paperShade)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.Colors.paperRule))
                    .shadow(color: .black.opacity(0.12), radius: 5, y: 3)
                    .rotationEffect(.degrees(Double(index) * 3.5))
                    .offset(x: 14 + depth * 6, y: 8 - depth * 7)
                }
            }
        }
    }

    private func heroStatus(_ available: [MateInboxItem]) -> some View {
        HStack(spacing: 8) {
            Group {
                if let feedback {
                    Text(feedback)
                } else if let checkInNotice {
                    Text(checkInNotice)
                } else if available.isEmpty || heartbeats.runningMateID != nil {
                    Text(checkInStatus)
                }
            }
            .font(DS.Fonts.caption)
            .foregroundStyle(DS.Colors.textSecondary)
            .lineLimit(1)
            Spacer(minLength: 0)
            checkInMenu
        }
        .padding(.horizontal, 6)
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
    private static let sheetWidth: CGFloat = 272
    private static let jitter: [CGFloat] = [0, 7, -4, 6, -6, 4, -7, 3]

    /// Rows of up to four tiles, each row centred, with a slight vertical jitter.
    static func clusterSlots(count: Int, width: CGFloat) -> (slots: [CGPoint], size: CGSize) {
        guard count > 0 else { return ([], .zero) }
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
        return (slots, CGSize(width: clusterWidth, height: height))
    }

    private func deckCluster(_ items: [MateInboxItem], active: MateInboxItem?, width: CGFloat) -> some View {
        let layout = Self.clusterSlots(count: items.count, width: width)
        let activeIndex = items.firstIndex { $0.id == active?.id }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if let proposal = item.proposal {
                    drawnTile(id: item.id, index: index, total: items.count, drawsOut: true) {
                        paperTile(item, proposal, index: index)
                            .frame(width: Self.tileSize.width, height: Self.tileSize.height)
                    }
                    .position(layout.slots[index])
                    .zIndex(activeIndex == index ? 20 : Double(index))
                }
            }
            if let activeIndex, let active, let proposal = active.proposal, deckPhase.acceptsActions {
                let slot = layout.slots[activeIndex]
                // Slide the plan out toward the middle so it never leaves the screen.
                let side: CGFloat = slot.x > layout.size.width / 2 ? -1 : 1
                let reach = Self.tileSize.width / 2 + Self.sheetWidth / 2 - 34
                planSheet(proposal, id: active.id, mateName: active.mateName)
                    .frame(width: Self.sheetWidth)
                    .position(x: slot.x + side * reach, y: slot.y + 14)
                    .zIndex(19)
                    .id(active.id)
                    .transition(.offset(x: -side * 90).combined(with: .opacity))
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .animation(motion(.spring(response: 0.3, dampingFraction: 0.86)), value: active?.id)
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
    private func planSheet(_ proposal: MateHeartbeatProposal, id: UUID, mateName: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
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
            notepadLabel(SetupLocalization.text("You’ll get"), icon: nil)
            notepadText(proposal.deliverable ?? proposal.title, color: DS.Colors.paperInk, weight: .semibold)
                .padding(.horizontal, 10)
                .background(alignment: .top) {
                    // A loose pen circle around what you get, drawn outside the line grid.
                    Capsule(style: .continuous)
                        .stroke(companionManager.themeColor, lineWidth: 1.6)
                        .padding(.top, -5)
                        .padding(.bottom, Notepad.lineSpacing - 4)
                        .rotationEffect(.degrees(-1.5))
                        .accessibilityHidden(true)
                }
            notepadText(isStarter(id) ? SetupLocalization.text("Answered right on your screen")
                        : proposal.recurrence == nil
                        ? SetupLocalization.format("Results in %@’s chat", mateName)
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
        .padding(.leading, 20)
        .padding(.trailing, 14)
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
                context.fill(Path(CGRect(x: 11, y: 0, width: 1, height: size.height)),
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

    private func paperTile(_ item: MateInboxItem, _ proposal: MateHeartbeatProposal, index: Int) -> some View {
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
                            Text(proposal.source ?? item.mateName)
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
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedControl, equals: .proposal(item.id))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(SetupLocalization.text("Shows the proposed plan"))

            Spacer(minLength: 10)
            HStack(spacing: 6) {
                if proposal.recurrence != nil {
                    Button(SetupLocalization.text("Review schedule")) { pin(item.id) }
                        .dsCapsuleButtonStyle(.paper)
                } else {
                    Button(isStarter(item.id) ? SetupLocalization.text("Try it")
                           : SetupLocalization.text("Approve")) { act(item.id, .approve) }
                        .dsCapsuleButtonStyle(.primary)
                    Button(SetupLocalization.text("Adjust")) { act(item.id, .adjust) }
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
        .zIndex(selected ? 1 : 0)
        .animation(motion(.spring(response: 0.28, dampingFraction: 0.8)), value: selected)
        .onHover { inside in hoverTile(item.id, inside: inside) }
    }

    private func toggleSelection(_ id: UUID) {
        hoverExit?.cancel()
        hoverExit = nil
        let nextSelection = pinnedID == id ? nil : id
        if nextSelection == nil { planHover = TodayPlanHover() }
        pinnedID = nextSelection
        selectedID = nextSelection
        feedback = nil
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
        if standaloneCard { trackPlanHover(.suggestion, id: id, inside: inside) }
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
                Text(showsStarters ? starterNote : SetupLocalization.text("Hover one to see its plan."))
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
        Button(SetupLocalization.text("Adjust")) { act(id, .adjust) }.dsCapsuleButtonStyle(.secondary)
            .focused($focusedControl, equals: .planAction(id, .adjust))
        Button(SetupLocalization.text("Dismiss")) { act(id, .skip) }.dsCapsuleButtonStyle(.quiet)
            .focused($focusedControl, equals: .planAction(id, .skip))
    }

    private func act(_ id: UUID, _ action: MateHeartbeatAction) {
        if let starter = TodayStarterIdeas.idea(id) {
            runStarter(starter, action)
            return
        }
        guard let result = companionManager.decideMateProposal(id: id, action: action) else {
            feedback = SetupLocalization.text("Couldn’t update this suggestion.")
            return
        }
        finish(result, proposalID: id)
    }

    /// Try it asks about the screen like the notch composer; Adjust opens it as a draft.
    private func runStarter(_ idea: MateHeartbeatProposal, _ action: MateHeartbeatAction) {
        hoverExit?.cancel()
        hoverExit = nil
        planHover = TodayPlanHover()
        selectedID = nil
        pinnedID = nil
        switch action {
        case .approve:
            // Close first so the dim and cards are gone before the screen is read.
            onCloseHome()
            let manager = companionManager
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(380))
                _ = manager.sendTypedMessage(idea.prompt, asHeyMateTalk: true)
            }
        case .adjust:
            onCloseHome()
            companionManager.openMate(id: companionManager.mateDirectory.defaultMateID)
            companionManager.updateCurrentDraft(idea.prompt)
            companionManager.openDesktopWindow(section: .chat)
        case .skip:
            dismissedStarters.hide(idea.id)
        }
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
private struct TodayProposalSketch: View {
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


/// Things HeyMate can always do, dealt when no mate has proposed anything.
nonisolated enum TodayStarterIdeas {
    private static func idea(_ key: String, title: String, prompt: String, deliverable: String,
                             source: String, plan: [String]) -> MateHeartbeatProposal {
        MateHeartbeatProposal(
            id: UUID(uuidString: key)!, title: SetupLocalization.text(title),
            whyNow: SetupLocalization.text("Works on whatever is on your screen."),
            prompt: SetupLocalization.text(prompt), needsApproval: nil,
            createdAt: .distantPast, expiresAt: .distantFuture,
            deliverable: SetupLocalization.text(deliverable), source: SetupLocalization.text(source),
            plan: plan.map { SetupLocalization.text($0) })
    }

    static let all: [MateHeartbeatProposal] = [
        idea("5EED0001-0000-4000-8000-000000000001",
             title: "Explain what’s on my screen",
             prompt: "Look at my screen and explain what I’m looking at in plain words.",
             deliverable: "A plain-language rundown, spoken and in chat", source: "On your screen",
             plan: ["Read what’s on your screen.", "Pick out what matters.", "Explain it in plain words."]),
        idea("5EED0001-0000-4000-8000-000000000002",
             title: "Draft a reply to this message",
             prompt: "Draft a reply to the message on my screen. Keep it short and friendly.",
             deliverable: "A reply draft ready to paste", source: "Mail, Slack or Messages",
             plan: ["Read the message on screen.", "Work out what it asks.", "Draft a short reply."]),
        idea("5EED0001-0000-4000-8000-000000000003",
             title: "Summarise this page in five points",
             prompt: "Summarise the page on my screen in five short bullet points.",
             deliverable: "Five bullet points", source: "Any page or document",
             plan: ["Read the page on screen.", "Find the key points.", "Write five short bullets."]),
        idea("5EED0001-0000-4000-8000-000000000004",
             title: "Show me where to click",
             prompt: "I’m stuck in this app. Point at what I should click next and tell me why.",
             deliverable: "A pointer on the right spot", source: "Any app",
             plan: ["Look at the app you’re in.", "Find the control you need.", "Point at it on screen."]),
        idea("5EED0001-0000-4000-8000-000000000005",
             title: "Turn this into a checklist",
             prompt: "Turn what’s on my screen into a short checklist of next steps.",
             deliverable: "A checklist of next steps", source: "Notes, docs or email",
             plan: ["Read what’s on screen.", "Pull out the actions.", "Order them as a checklist."]),
        idea("5EED0001-0000-4000-8000-000000000006",
             title: "Proofread what I’m writing",
             prompt: "Proofread the text I’m writing on screen. Point out mistakes and suggest fixes.",
             deliverable: "Fixes for typos and unclear lines", source: "Whatever you’re writing",
             plan: ["Read your draft on screen.", "Spot typos and unclear lines.", "Suggest clean fixes."]),
        idea("5EED0001-0000-4000-8000-000000000007",
             title: "Compare the options on screen",
             prompt: "Compare the options on my screen and tell me which one fits best and why.",
             deliverable: "A pick with the reasons", source: "Shops, plans or pricing pages",
             plan: ["Read the options on screen.", "Weigh them side by side.", "Recommend one and say why."]),
        idea("5EED0001-0000-4000-8000-000000000008",
             title: "Find the mistake in this",
             prompt: "Check what’s on my screen for mistakes, wrong numbers or anything that doesn’t add up.",
             deliverable: "What looks wrong and why", source: "Sheets, docs or code",
             plan: ["Read what’s on screen.", "Check the numbers and logic.", "Flag anything off."]),
        idea("5EED0001-0000-4000-8000-000000000009",
             title: "Make this sound clearer",
             prompt: "Rewrite the text I’m working on so it’s clearer and shorter. Keep my meaning.",
             deliverable: "A tighter rewrite", source: "Whatever you’re writing",
             plan: ["Read your text on screen.", "Cut what isn’t needed.", "Rewrite it clearly."]),
        idea("5EED0001-0000-4000-8000-000000000010",
             title: "Explain this error",
             prompt: "Explain the error on my screen in plain words and tell me how to fix it.",
             deliverable: "The cause and a fix", source: "Terminal, browser or app",
             plan: ["Read the error on screen.", "Work out the cause.", "Suggest a fix."]),
        idea("5EED0001-0000-4000-8000-000000000011",
             title: "Pull out the key dates",
             prompt: "Find every date, deadline and time on my screen and list them in order.",
             deliverable: "Dates and deadlines in order", source: "Emails, docs or pages",
             plan: ["Scan what’s on screen.", "Find dates and deadlines.", "List them in order."]),
        idea("5EED0001-0000-4000-8000-000000000012",
             title: "Teach me this app",
             prompt: "Walk me through the app on my screen. Point at the main parts and what they do.",
             deliverable: "A guided tour with pointers", source: "Any app",
             plan: ["Look at the app you’re in.", "Pick the main parts.", "Point at each and explain."]),
        idea("5EED0001-0000-4000-8000-000000000013",
             title: "What should I reply first?",
             prompt: "Look at the messages on my screen and tell me which ones need a reply first and why.",
             deliverable: "A short reply order", source: "Mail, Slack or Messages",
             plan: ["Read the messages on screen.", "Spot what’s urgent.", "Rank what to answer first."]),
        idea("5EED0001-0000-4000-8000-000000000014",
             title: "Give me the short version",
             prompt: "Give me a two-sentence version of what’s on my screen.",
             deliverable: "Two sentences", source: "Any page, doc or thread",
             plan: ["Read what’s on screen.", "Find the main point.", "Say it in two sentences."]),
        idea("5EED0001-0000-4000-8000-000000000015",
             title: "Turn this into a table",
             prompt: "Turn the information on my screen into a clean table I can paste.",
             deliverable: "A table ready to paste", source: "Pages, notes or lists",
             plan: ["Read the details on screen.", "Pick the columns.", "Lay it out as a table."]),
        idea("5EED0001-0000-4000-8000-000000000016",
             title: "Ask me questions about this",
             prompt: "Quiz me with three questions about what’s on my screen, then check my answers.",
             deliverable: "Three questions and feedback", source: "Anything you’re learning",
             plan: ["Read what’s on screen.", "Write three questions.", "Check your answers."]),
        idea("5EED0001-0000-4000-8000-000000000017",
             title: "Spot what I might miss",
             prompt: "Look at my screen and point out anything important I might be overlooking.",
             deliverable: "The things worth a second look", source: "Forms, contracts or plans",
             plan: ["Read what’s on screen.", "Look for fine print and gaps.", "Point at what matters."]),
        idea("5EED0001-0000-4000-8000-000000000018",
             title: "Translate this for me",
             prompt: "Translate the text on my screen into English and keep the tone.",
             deliverable: "A natural translation", source: "Any page or message",
             plan: ["Read the text on screen.", "Translate it.", "Keep the tone natural."]),
        idea("5EED0001-0000-4000-8000-000000000019",
             title: "Write a title and summary",
             prompt: "Suggest a clear title and a one-line summary for what I’m working on.",
             deliverable: "A title and one line", source: "Docs, posts or PRs",
             plan: ["Read your work on screen.", "Find the main idea.", "Write a title and a line."]),
        idea("5EED0001-0000-4000-8000-000000000020",
             title: "Plan my next hour",
             prompt: "Based on what’s on my screen, suggest what I should do in the next hour, in order.",
             deliverable: "An hour, step by step", source: "Calendar, tasks or inbox",
             plan: ["Look at what’s on screen.", "Pick what matters most.", "Lay out the next hour."]),
        idea("5EED0001-0000-4000-8000-000000000021",
             title: "Help me decide",
             prompt: "Help me decide what to do about what’s on my screen. Give pros, cons and a pick.",
             deliverable: "Pros, cons and a pick", source: "Any choice on screen",
             plan: ["Read the choice on screen.", "Weigh pros and cons.", "Recommend one."]),
    ]

    static let setSize = 7
    /// Which set of seven the deck shows. Refresh moves it on.
    static let roundKey = "notchStarterIdeasRound"

    static func contains(_ id: UUID) -> Bool { all.contains { $0.id == id } }
    static func idea(_ id: UUID) -> MateHeartbeatProposal? { all.first { $0.id == id } }

    static func items(mateID: UUID, mateName: String, hidden: Set<UUID>, round: Int = 0) -> [MateInboxItem] {
        let sets = max(1, all.count / setSize)
        let start = ((round % sets + sets) % sets) * setSize
        let rotated = Array(all[start...] + all[..<start])
        return rotated.filter { !hidden.contains($0.id) }.prefix(setSize).map { idea in
            MateInboxItem(id: idea.id, mateID: mateID, mateName: mateName, chatID: idea.id,
                          createdAt: .distantPast, kind: .proposal(idea))
        }
    }

    /// Starters dismissed today. They come back the next day.
    struct Dismissed: RawRepresentable {
        static let key = "notchDismissedStarterIdeas"
        private(set) var day: String
        private(set) var storedIDs: Set<UUID>

        init() { day = Self.today(); storedIDs = [] }

        init?(rawValue: String) {
            let parts = rawValue.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            day = parts[0]
            storedIDs = Set(parts[1].split(separator: ",").compactMap { UUID(uuidString: String($0)) })
        }

        var rawValue: String { day + "|" + storedIDs.map(\.uuidString).sorted().joined(separator: ",") }
        var ids: Set<UUID> { day == Self.today() ? storedIDs : [] }

        mutating func hide(_ id: UUID) {
            if day != Self.today() { day = Self.today(); storedIDs = [] }
            storedIDs.insert(id)
        }

        private static func today() -> String {
            let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
            return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
        }
    }
}

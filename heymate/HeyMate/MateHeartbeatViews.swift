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
    var plansBesideGallery = false
    var onDetailChanged: (Bool) -> Void = { _ in }
    @ObservedObject private var inbox = MateInboxStore.shared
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
        let activeMates = Set(companionManager.mates.filter { !$0.archived }.map(\.id))
        return MateInboxItem.todayProposals(in: inbox.items, for: activeMates,
                                           now: max(.now, lastProposalExpiry))
    }

    var body: some View {
        let available = proposals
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
        return GeometryReader { geometry in
            let layout = plansBesideGallery
                ? AnyLayout(HStackLayout(alignment: .top, spacing: NotchHomeCard.gap))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: NotchHomeCard.gap))
            let active = items.first { $0.id == selectedID }
            layout {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            DSSectionLabel(title: SetupLocalization.text("Today"))
                            Spacer()
                            if deckPhase.showsGallery {
                                Button {
                                    retractGallery(tileCount: items.count)
                                } label: {
                                    Label(SetupLocalization.text("Stack"), systemImage: "rectangle.stack")
                                }
                                .dsCapsuleButtonStyle(.quiet)
                                .accessibilityLabel(SetupLocalization.text("Retract suggestions"))
                                .focused($focusedControl, equals: .retractSuggestions)
                                .disabled(!deckPhase.acceptsActions)
                            }
                        }
                        if deckPhase.showsGallery {
                            proposalTiles(items, drawsOut: true)
                            if count > items.count {
                                Button(SetupLocalization.format("Show all %lld", count)) {
                                    pendingDeckFocus = focusedControl == .showAllSuggestions
                                        ? .proposal(available[items.count].id) : nil
                                    showsAll = true
                                    drawGallery(from: items.count, to: count)
                                }
                                .dsCapsuleButtonStyle(.secondary)
                                .focused($focusedControl, equals: .showAllSuggestions)
                                .disabled(deckPhase != .gallery)
                            }
                        } else {
                            deckPreview(items, count: count)
                                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                        }
                        if let feedback {
                            Text(feedback).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
                        }
                    }
                    .padding(14)
                    .environment(\.layoutDirection, contentDirection)
                }
                .frame(height: plansBesideGallery ? min(geometry.size.height, 300) : nil)
                .frame(minWidth: plansBesideGallery ? NotchHomeCard.standardCardWidth : 0,
                       maxWidth: plansBesideGallery ? NotchHomeCard.standardCardWidth : .infinity)
                .background { gallerySurface }
                .zIndex(1)

                if let active, let proposal = active.proposal {
                    ScrollView {
                        proposalDetails(active, proposal)
                            .id(active.id)
                            .padding(5)
                            .environment(\.layoutDirection, contentDirection)
                    }
                    .frame(maxWidth: .infinity)
                    .background { gallerySurface }
                    .onHover { inside in trackPlanHover(.plan, id: active.id, inside: inside) }
                    .transition(.move(edge: plansBesideGallery ? .leading : .top).combined(with: .opacity))
                }
            }
            .animation(motion(.easeOut(duration: 0.22)), value: active?.id)
            .animation(motion(.easeOut(duration: 0.20)), value: deckPhase.showsGallery)
            .animation(motion(.easeOut(duration: 0.20)), value: showsAll)
        }
        .environment(\.layoutDirection, .leftToRight)
        .onDisappear {
            detailRetraction?.cancel()
            resetGallery()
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

    @ViewBuilder
    private func deckPreview(_ items: [MateInboxItem], count: Int) -> some View {
        if let item = items.first, let proposal = item.proposal {
            VStack(alignment: .leading, spacing: 12) {
                Text(suggestionCount(count))
                    .font(DS.Fonts.caption)
                    .foregroundStyle(DS.Colors.textSecondary)
                    .monospacedDigit()
                ZStack {
                    if count > 1 {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(DS.Colors.surface2)
                            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(DS.Colors.borderSubtle) }
                            .rotationEffect(.degrees(5))
                            .offset(x: 3, y: 2)
                            .accessibilityHidden(true)
                    }
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(proposal.deliverable ?? proposal.title)
                                .font(DS.Fonts.control.weight(.semibold))
                                .lineLimit(3)
                            Text(item.mateName).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
                        }
                        Spacer(minLength: 0)
                        TodayProposalSketch(proposal: proposal, ink: companionManager.themeColor)
                            .frame(width: 60, height: 52)
                            .accessibilityHidden(true)
                    }
                    .padding(12)
                    .frame(minHeight: 84)
                    .background(DS.Colors.surface2, in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(DS.Colors.borderSubtle) }
                }
                Button {
                    pendingDeckFocus = focusedControl == .showSuggestions ? .retractSuggestions : nil
                    drawGallery(from: 0, to: items.count)
                } label: {
                    Label(SetupLocalization.text("Show suggestions"), systemImage: "rectangle.stack")
                }
                .dsCapsuleButtonStyle(.primary)
                .focused($focusedControl, equals: .showSuggestions)
            }
        } else if feedback == nil {
            Text(SetupLocalization.text("No suggestions yet.")).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
        }
    }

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
        deckMotion = Task { @MainActor in
            for count in TodayDeckPhase.drawCounts(from: visible, to: total) {
                try? await Task.sleep(for: .milliseconds(48))
                guard !Task.isCancelled else { return }
                deckPhase = .drawing(count)
            }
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

    private var gallerySurface: some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        return shape.fill(DS.Colors.surface1)
            .overlay {
                shape.fill(.linearGradient(colors: [companionManager.themeColor.opacity(0.16), .clear],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay { shape.strokeBorder(DS.Colors.borderSubtle) }
    }

    private func proposalTiles(_ items: [MateInboxItem], drawsOut: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if let proposal = item.proposal {
                    let drawn = !drawsOut || index < deckPhase.visibleCount(total: items.count)
                    let interactive = drawn && (!drawsOut || deckPhase.acceptsActions)
                    proposalButton(item, proposal)
                        .offset(x: drawn ? 0 : 16, y: drawn ? 0 : -18 - 28 * CGFloat(min(index, 3)))
                        .scaleEffect(drawn ? 1 : 0.88, anchor: .topLeading)
                        .opacity(drawn ? 1 : 0)
                        .allowsHitTesting(interactive)
                        .disabled(!interactive)
                        .accessibilityHidden(!interactive)
                        .transition(drawsOut ? .move(edge: .top).combined(with: .opacity) : .identity)
                        .animation(motion(.easeOut(duration: 0.18)), value: drawn)
                }
            }
        }
        .onChange(of: focusedControl) { previous, focus in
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
        .onChange(of: items.map(\.id)) { _, ids in
            if let pinnedID, !ids.contains(pinnedID) { self.pinnedID = nil }
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        }
    }

    private func proposalList(_ items: [MateInboxItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            proposalTiles(items)
            if let item = items.first(where: { $0.id == selectedID }), let proposal = item.proposal {
                proposalDetails(item, proposal).id(item.id)
            }
            if let feedback {
                Text(feedback).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
            }
        }
    }

    private func proposalButton(_ item: MateInboxItem, _ proposal: MateHeartbeatProposal) -> some View {
        let selected = selectedID == item.id
        return Button {
            hoverExit?.cancel()
            hoverExit = nil
            let nextSelection = pinnedID == item.id ? nil : item.id
            if nextSelection == nil { planHover = TodayPlanHover() }
            pinnedID = nextSelection
            selectedID = nextSelection
            feedback = nil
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
        .onHover { inside in
            if standaloneCard, !deckPhase.acceptsActions { return }
            if inside, pinnedID == nil, focusedControl?.planID == nil { selectedID = item.id }
            if standaloneCard { trackPlanHover(.suggestion, id: item.id, inside: inside) }
        }
        .accessibilityAddTraits(selectedID == item.id ? .isSelected : [])
        .accessibilityHint(SetupLocalization.text("Shows the proposed plan"))
    }

    private func proposalDetails(_ item: MateInboxItem, _ proposal: MateHeartbeatProposal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                DSSectionLabel(title: SetupLocalization.text("You’ll get"))
                if standaloneCard {
                    Spacer()
                    Button {
                        hoverExit?.cancel()
                        hoverExit = nil
                        planHover = TodayPlanHover()
                        pinnedID = nil
                        selectedID = nil
                        dismissedFocusedPlan = item.id
                        focusedControl = .proposal(item.id)
                    } label: {
                        Image(systemName: "xmark").font(DS.Glyph.small).dsIconHitArea(22)
                    }
                    .buttonStyle(.plain)
                    .focused($focusedControl, equals: .closePlan(item.id))
                    .accessibilityLabel(SetupLocalization.text("Close plan"))
                }
            }
            Text(proposal.deliverable ?? proposal.title)
                .font(DS.Fonts.control.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if proposal.recurrence == nil {
                Label(SetupLocalization.format("Results in %@’s chat", item.mateName), systemImage: "bubble.left")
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
                    Text("\(index + 1). \(plan[index])")
                }
                if proposal.recurrence == nil {
                    DisclosureGroup(SetupLocalization.text("Task instructions")) {
                        Text(proposal.prompt).foregroundStyle(DS.Colors.textSecondary).textSelection(.enabled)
                    }
                    .disclosureGroupStyle(.ds)
                    .focused($focusedControl, equals: .taskInstructions(item.id))
                }
            } else if proposal.recurrence == nil {
                Text(proposal.prompt).foregroundStyle(DS.Colors.textSecondary).textSelection(.enabled)
            }
            if let approval = proposal.needsApproval {
                Label(approval, systemImage: "hand.raised").foregroundStyle(DS.Colors.textSecondary)
            }
            if let recurrence = proposal.recurrence {
                MateRecurringProposalControls(id: item.id, task: proposal.prompt, schedule: recurrence, mateName: item.mateName,
                    focus: standaloneCard ? $focusedControl : nil,
                    confirm: { review in
                        guard let result = companionManager.confirmRecurringMateProposal(review) else { return false }
                        finish(result, proposalID: item.id)
                        return true
                    }, dismiss: { act(item.id, .skip) })
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { proposalActions(item.id) }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { proposalActions(item.id) }
                }
            }
        }
        .font(DS.Fonts.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(DS.Colors.surface2, in: RoundedRectangle(cornerRadius: 10))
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
    let act: (MateHeartbeatAction) -> Bool
    let confirmSchedule: (MateProposalScheduleReview) -> Bool
    @State private var actionError: String?
    @State private var showsInstructions = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(item.mateName).font(DS.Fonts.caption.weight(.semibold))
                Text("Proposes").font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
                Spacer()
                Text(proposal.createdAt.formatted(date: .omitted, time: .shortened))
                    .font(DS.Fonts.micro).foregroundStyle(DS.Colors.textTertiary)
                Button {
                    MateSettingsRouter.shared.open(mateID: item.mateID, section: .proactive)
                } label: {
                    Image(systemName: "gearshape").font(DS.Glyph.small).foregroundStyle(DS.Colors.textTertiary)
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help("Check-in settings for \(item.mateName)")
                .accessibilityLabel("Check-in settings for \(item.mateName)")
            }
            Text(proposal.title).font(DS.Fonts.body)
            Text(proposal.whyNow).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
            if let needsApproval = proposal.needsApproval {
                Label(needsApproval, systemImage: "hand.raised")
                    .font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
            }
            DisclosureGroup("Task instructions", isExpanded: $showsInstructions) {
                Text(proposal.prompt).font(DS.Fonts.caption).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }.font(DS.Fonts.caption)
            if let recurrence = proposal.recurrence {
                MateRecurringProposalControls(id: item.id, task: proposal.prompt, schedule: recurrence, mateName: item.mateName,
                    confirm: confirmSchedule, dismiss: { actionError = act(.skip) ? nil : "Couldn’t dismiss this proposal." })
            } else {
                HStack {
                    if item.isQueuedProposal {
                        Label("Queued until \(item.mateName) is free", systemImage: "clock")
                            .foregroundStyle(DS.Colors.textSecondary)
                        Spacer()
                        Button("Cancel") {
                            actionError = act(.skip) ? nil : "Couldn’t cancel this proposal. Try again."
                        }
                    } else {
                        Button("Approve") {
                            actionError = act(.approve) ? nil : "Couldn’t approve this proposal. Try again."
                        }
                        Button("Adjust") { actionError = act(.adjust) ? nil : "Couldn’t open a draft for this proposal. Try again." }
                        Spacer()
                        Button("Skip") { actionError = act(.skip) ? nil : "Couldn’t skip this proposal. Try again." }
                    }
                }.font(DS.Fonts.caption)
            }
            if let actionError {
                Text(actionError)
                    .font(DS.Fonts.caption).foregroundStyle(DS.Colors.warningText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(DS.Colors.surface2, in: RoundedRectangle(cornerRadius: 12))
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
        .foregroundStyle(DS.Colors.textSecondary)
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

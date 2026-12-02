import Combine
import SwiftUI

nonisolated enum TodayDeckPhase: Equatable {
    case stack, drawing(Int), gallery, retracting(Int)

    static let previewCount = 3

    var showsGallery: Bool { self != .stack }
    var acceptsActions: Bool {
        if case .retracting = self { return false }
        return showsGallery
    }

    func visibleCount(total: Int) -> Int {
        switch self {
        case .stack: 0
        case .drawing(let count), .retracting(let count): min(count, total)
        case .gallery: total
        }
    }

    var settled: Self { acceptsActions ? .gallery : .stack }

    /// Draw at most three groups so a long inbox can open promptly.
    static func drawCounts(from visible: Int, to total: Int) -> [Int] {
        let additional = total - visible
        guard additional > 0 else { return [] }
        let groups = min(additional, previewCount)
        return (1...groups).map { visible + additional * $0 / groups }
    }

    static func retractCounts(from visible: Int) -> [Int] {
        let preview = min(visible, previewCount)
        let groups = drawCounts(from: preview, to: visible)
        return groups.isEmpty
            ? Array((0..<preview).reversed())
            : Array(groups.dropLast().reversed()) + [preview] + (0..<preview).reversed()
    }
}

nonisolated struct TodayPlanHover {
    enum Region { case suggestion, plan }

    private(set) var suggestionID: UUID?
    private var planID: UUID?

    mutating func update(_ region: Region, id: UUID, inside: Bool) {
        switch region {
        case .suggestion:
            if inside { suggestionID = id }
            else if suggestionID == id { suggestionID = nil }
        case .plan:
            if inside { planID = id }
            else if planID == id { planID = nil }
        }
    }

    func contains(_ id: UUID) -> Bool { suggestionID == id || planID == id }

    func keepsPlanOpen(_ id: UUID, keyboardPlanID: UUID?) -> Bool {
        contains(id) || keyboardPlanID == id
    }
}

/// The notch home: content that drops out of the notch over the dimmed
/// screen. It rests at a compact size and fills the screen when the Today
/// deck spreads.
nonisolated enum NotchHomeLayout {
    static let gap: CGFloat = 12
    /// The window: the black panel in the middle and room either side for
    /// the other cards, which hang outside the panel as small tilted notes.
    static let restingSize = CGSize(width: 980, height: 440)
    /// The black panel itself, hanging from the notch with one card in it.
    static let panelWidth: CGFloat = 600
    static let noteSize = CGSize(width: 156, height: 108)
    /// Spread fills the visible screen; the frame clamps it.
    static let spreadSize = CGSize(width: 100_000, height: 100_000)
    /// The spread deck's content stays readable on wide displays.
    static let spreadContentWidth: CGFloat = 1320
    /// Without a notch the home floats this far under the menu bar.
    static let floatingDrop: CGFloat = 8
    static let bottomRadius: CGFloat = 30
    static let planWidth: CGFloat = 300

    /// `docked` homes share their top edge with the screen so the black
    /// reads as the notch itself growing.
    static func frame(notch: CGRect, screen: CGRect, visible: CGRect, docked: Bool, spread: Bool) -> CGRect {
        let size = spread ? spreadSize : restingSize
        let top = docked ? screen.maxY : visible.maxY - floatingDrop
        let width = max(1, min(size.width, visible.width - 2 * gap))
        let height = max(1, min(size.height, top - visible.minY - gap))
        let left = max(visible.minX + gap, min(notch.midX - width / 2, visible.maxX - gap - width))
        return CGRect(x: left, y: top - height, width: width, height: height)
    }

    /// Where the home starts and ends its open and close: a notch-high strip
    /// at the home's own width, hanging from the same top edge. Only the
    /// height animates, so the content (pinned top-left in the window) drops
    /// straight down out of the notch instead of sliding in sideways.
    static func launchFrame(for home: CGRect, from notch: CGRect) -> CGRect {
        let height = min(home.height, max(notch.height, 1))
        return CGRect(x: home.minX, y: home.maxY - height, width: home.width, height: height)
    }
}

/// The size the home's content lays out at. The window can be smaller
/// while it opens or spreads; the content stays put and is revealed.
@MainActor
final class NotchHomeSizing: ObservableObject {
    @Published var size: CGSize

    init(size: CGSize) { self.size = size }
}

struct NotchFocusBackdrop: View {
    var body: some View {
        // Darkest along the top, so the menu bar and browser bars beside the
        // black panel fade into it and the panel stops reading as a box.
        // Fades out by the lower third so the rest of the screen stays usable.
        LinearGradient(stops: [
            .init(color: .black.opacity(0.9), location: 0),
            .init(color: .black.opacity(0.78), location: 0.12),
            .init(color: .black.opacity(0.45), location: 0.38),
            .init(color: .black.opacity(0.18), location: 0.62),
            .init(color: .black.opacity(0.06), location: 1)
        ], startPoint: .top, endPoint: .bottom)
            .accessibilityHidden(true)
    }
}

struct NotchHomeFiles: View {
    @ObservedObject var companionManager: CompanionManager
    var isVisible = true

    var body: some View {
        let mate = companionManager.notchShelfMate
        NotchFileShelfView(shelf: companionManager.notchFileShelf, mate: mate, isVisible: isVisible) { urls in
            if let mate { companionManager.attachNotchShelfFiles(urls, to: mate.id) }
        }
    }
}


/// The notch home: one black surface hanging from the notch. Corner pills
/// sit beside the hardware notch, a greeting leads, and Today's suggestions
/// are the one hero card. Mates, usage, chat and settings stay a click away.
struct NotchUnifiedHome: View {
    enum Section: Hashable { case today, mates }
    /// The Today section's cards. One sits in the panel; the others hang
    /// outside it as notes, in this order from left to right.
    enum Page: Hashable, CaseIterable { case mates, ideas, usage }

    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var sizing: NotchHomeSizing
    /// Height of the strip the hardware notch covers. Zero when floating.
    let topInset: CGFloat
    /// Width the corner pills keep clear around the hardware notch.
    let notchWidth: CGFloat
    var onClose: () -> Void = {}
    var onSpreadChanged: (Bool) -> Void = { _ in }
    var startsSpread = false
    var startsOnUsage = false
    @ObservedObject var inbox: MateInboxStore = .shared

    @AppStorage(NotchUsageStore.reduceMotionKey) private var reducesNotchMotion = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var section: Section = .today
    @State private var spread = false
    @State private var showsAbout = false
    @State private var page: Page = .ideas
    @State private var hoveredNote: Page?
    @ObservedObject private var usageStore = NotchUsageStore.shared

    private var docked: Bool { topInset > 0 }

    private var panelWidth: CGFloat { spread ? sizing.size.width : min(NotchHomeLayout.panelWidth, sizing.size.width) }

    var body: some View {
        ZStack(alignment: .top) {
            if !spread, section == .today {
                notes.transition(.opacity)
            }
            VStack(spacing: 0) {
                topBand
                // The open card fills the panel; Today carries the greeting.
                if !spread, section == .mates {
                    greeting
                        .padding(.top, docked ? 2 : 8)
                        .transition(.opacity)
                }
                sectionContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !spread, section == .today {
                    pageDots.padding(.top, 6)
                }
                if !spread {
                    bottomBand.transition(.opacity)
                }
            }
            .frame(width: panelWidth, height: sizing.size.height)
            // A solid black panel that reads as the notch itself growing; the
            // spread deck has no panel and uses the whole dimmed screen.
            .background {
                if !spread {
                    homePanel.transition(.opacity)
                }
            }
        }
        .frame(width: sizing.size.width, height: sizing.size.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.companionMotionSuppressed, reducesNotchMotion)
        .environment(\.layoutDirection, SetupLocalization.isRightToLeft ? .rightToLeft : .leftToRight)
        .animation(motion(.easeOut(duration: 0.2)), value: spread)
        .animation(motion(.easeOut(duration: 0.2)), value: section)
        .onChange(of: section) { _, current in
            if current != .today, spread { setSpread(false) }
        }
        .onChange(of: spread) { _, spreading in if spreading { page = .ideas } }
        .onAppear { if startsOnUsage { page = .usage } }
        .accessibilityIdentifier("notch-home")
    }

    // MARK: Cards and notes

    private var pages: [Page] { Page.allCases.filter { $0 != .usage || showsUsagePill } }

    private func select(_ target: Page) {
        guard target != page else { return }
        withAnimation(motion(.spring(response: 0.46, dampingFraction: 0.82))) { page = target }
    }

    /// The cards not in the panel, as small tilted notes. They always hang
    /// together on the right of the panel, in card order, whichever is open.
    private var notes: some View {
        let right = pages.filter { $0 != page }
        let margin = (sizing.size.width - panelWidth) / 2
        let note = NotchHomeLayout.noteSize
        let top = max(topInset, 44) + 30
        return ZStack(alignment: .topLeading) {
            ForEach(Array(right.enumerated()), id: \.element) { n, target in
                noteView(target)
                    .rotationEffect(.degrees(5 - Double(n) * 3))
                    .position(x: sizing.size.width - margin + 12 + note.width / 2 - CGFloat(n) * 4,
                              y: top + note.height / 2 + CGFloat(n) * 124)
            }
        }
        .frame(width: sizing.size.width, height: sizing.size.height, alignment: .topLeading)
    }

    private func noteView(_ target: Page) -> some View {
        let hovered = hoveredNote == target
        return Button { select(target) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(noteTitle(target).uppercased())
                    .font(DS.Fonts.micro)
                    .tracking(0.6)
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                    .background(DS.Colors.paperStrip)
                VStack(alignment: .leading, spacing: 3) {
                    if target == .usage {
                        NotchUsageView(companionManager: companionManager, compact: true, onPaper: true)
                    } else {
                        Text(noteHeadline(target))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(companionManager.themeColor)
                            .lineLimit(1)
                        Text(noteDetail(target))
                            .font(DS.Fonts.micro.weight(.semibold))
                            .foregroundStyle(DS.Colors.paperInk)
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(width: NotchHomeLayout.noteSize.width, height: NotchHomeLayout.noteSize.height)
            .background(DS.Colors.paper)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: hovered ? 16 : 10, y: hovered ? 10 : 6)
            .environment(\.colorScheme, .light)
            .scaleEffect(hovered ? 1.05 : 1)
            .offset(y: hovered ? -4 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .onHover { inside in
            withAnimation(motion(.easeOut(duration: 0.15))) { hoveredNote = inside ? target : (hoveredNote == target ? nil : hoveredNote) }
        }
        .help(SetupLocalization.format("Open %@", noteTitle(target)))
        .accessibilityLabel(SetupLocalization.format("Open %@", noteTitle(target)))
        .accessibilityIdentifier("notch-home-note-\(noteTitle(target).lowercased())")
    }

    private func noteTitle(_ target: Page) -> String {
        switch target {
        case .mates: SetupLocalization.text("Mates")
        case .ideas: SetupLocalization.text("Today’s ideas")
        case .usage: SetupLocalization.text("AI usage")
        }
    }

    private var matesNeedingYou: [String] {
        var names: [String] = []
        for item in inbox.blockingItems where !names.contains(item.mateName) { names.append(item.mateName) }
        return names
    }

    private func noteHeadline(_ target: Page) -> String {
        switch target {
        case .mates:
            let count = matesNeedingYou.count
            return count == 0 ? SetupLocalization.text("✓ All caught up")
                : count == 1 ? SetupLocalization.text("✦ 1 needs you")
                : SetupLocalization.format("✦ %lld need you", count)
        case .ideas:
            let count = todayCount
            return count == 1 ? SetupLocalization.text("✦ 1 idea") : SetupLocalization.format("✦ %lld ideas", count)
        case .usage: return ""
        }
    }

    private func noteDetail(_ target: Page) -> String {
        switch target {
        case .mates:
            let names = matesNeedingYou
            return names.isEmpty ? SetupLocalization.text("Nothing waiting") : names.joined(separator: ", ")
        case .ideas: return SetupLocalization.text("Pick what I take on today")
        case .usage: return ""
        }
    }

    private var todayCount: Int {
        let active = Set(companionManager.mates.filter { !$0.archived }.map(\.id))
        return MateInboxItem.todayProposals(in: inbox.items, for: active, now: .now).count
    }

    private var pageDots: some View {
        HStack(spacing: 6) {
            ForEach(pages, id: \.self) { target in
                Button { select(target) } label: {
                    Capsule()
                        .fill(target == page ? DS.Colors.textPrimary : Color.white.opacity(0.22))
                        .frame(width: target == page ? 18 : 7, height: 7)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .accessibilityLabel(noteTitle(target))
                .accessibilityAddTraits(target == page ? .isSelected : [])
            }
        }
        .animation(motion(.easeOut(duration: 0.2)), value: page)
    }

    // MARK: Corner pills

    private var topBand: some View {
        // Nothing beside the notch: the panel reads as the notch growing.
        // Switching sections and Settings live in the bottom row.
        Color.clear
            .frame(height: spread ? max(topInset, 44) : max(topInset, 12))
    }

    private var sectionSwitch: some View {
        HStack(spacing: 2) {
            sectionButton(.today, icon: "rectangle.stack", label: "Today")
            sectionButton(.mates, icon: "bubble.left.and.bubble.right", label: "Mates")
        }
        .padding(3)
        .background(Capsule(style: .continuous).fill(DS.Colors.surface1))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.06)))
    }

    private func sectionButton(_ target: Section, icon: String, label: String) -> some View {
        let selected = section == target
        return Button {
            section = target
        } label: {
            Image(systemName: icon)
                .font(DS.Glyph.small)
                .foregroundStyle(selected ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                .frame(width: 34, height: 24)
                .background(Capsule(style: .continuous).fill(selected ? DS.Colors.surface3 : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(SetupLocalization.text(label))
        .accessibilityLabel(SetupLocalization.text(label))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("notch-home-section-\(label.lowercased())")
    }

    /// Square top edge when docked under the notch, so the black continues
    /// the notch; rounded all round when it floats under the menu bar.
    private var homePanel: some View {
        let radius = NotchHomeLayout.bottomRadius
        let top: CGFloat = docked ? 0 : radius
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                      bottomTrailingRadius: radius, topTrailingRadius: top, style: .continuous)
            .fill(Color.black)
            .overlay {
                UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                       bottomTrailingRadius: radius, topTrailingRadius: top, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07))
            }
            .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
    }

    /// AI usage is one small pill in the bottom row: a ring per tool and the
    /// next reset. It opens the fuller view.
    private var showsUsagePill: Bool { !usageStore.displayedProviders.isEmpty }

    private var usagePill: some View {
        let onUsage = section == .today && page == .usage
        return Button {
            // Swap the usage card into the panel, and back again.
            if section != .today { section = .today }
            select(onUsage ? .ideas : .usage)
        } label: {
            NotchUsageView(companionManager: companionManager, compact: true)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Capsule(style: .continuous).fill(onUsage ? DS.Colors.surface3 : DS.Colors.surface1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(SetupLocalization.text(onUsage ? "Back to Today" : "AI usage"))
        .accessibilityLabel(SetupLocalization.text(onUsage ? "Back to Today" : "AI usage"))
        .accessibilityIdentifier("notch-home-usage")
    }

    /// AI usage in full, as the card beside Today: rings, quota windows,
    /// resets and live sessions per tool.
    private var usageCard: some View {
        // Same cream paper as Today: white rows, rings on dark discs.
        NotchUsageView(companionManager: companionManager, floating: true, onPaper: true)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background { PaperSurface(cornerRadius: 22) }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.colorScheme, .light)
            .accessibilityIdentifier("notch-home-usage-card")
    }

    private func iconPill(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(DS.Glyph.small)
                .foregroundStyle(DS.Colors.textPrimary.opacity(0.85))
                .frame(width: 32, height: 30)
                .background(Circle().fill(DS.Colors.surface1))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.06)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(SetupLocalization.text(label))
        .accessibilityLabel(SetupLocalization.text(label))
    }

    // MARK: Greeting

    private var greeting: some View {
        VStack(spacing: 4) {
            Text(Self.greetingLine(name: Self.firstName, date: .now))
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(DS.Colors.textPrimary)
            Text(subtitle)
                .font(DS.Fonts.bodyLarge.weight(.medium))
                .foregroundStyle(DS.Colors.textSecondary)
                .monospacedDigit()
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        switch section {
        case .mates:
            let count = companionManager.mates.filter { !$0.archived }.count
            return count == 1 ? SetupLocalization.text("1 mate on your team")
                : SetupLocalization.format("%lld mates on your team", count)
        case .today:
            let active = Set(companionManager.mates.filter { !$0.archived }.map(\.id))
            let count = MateInboxItem.todayProposals(in: inbox.items, for: active, now: .now).count
            switch count {
            case 0: return SetupLocalization.text("Nothing waiting on you")
            case 1: return SetupLocalization.text("1 idea for today")
            default: return SetupLocalization.format("%lld ideas for today", count)
            }
        }
    }

    nonisolated static var firstName: String? {
        NSFullUserName().split(separator: " ").first.map(String.init)
    }

    nonisolated static func greetingLine(name: String?, date: Date, calendar: Calendar = .current) -> String {
        let hour = calendar.component(.hour, from: date)
        let part = switch hour {
        case 5..<12: "Morning"
        case 12..<17: "Afternoon"
        default: "Evening"
        }
        guard let name, !name.isEmpty else { return SetupLocalization.text(part + ".") }
        return SetupLocalization.format(part + ", %@.", name)
    }

    // MARK: Sections

    @ViewBuilder
    private var sectionContent: some View {
        switch section {
        case .today:
            // The panel holds one card. Today stays alive underneath while
            // another card is in, so its deck keeps its place and can spread.
            ZStack {
                NotchTodayProposals(companionManager: companionManager, floating: true, standaloneCard: true,
                                    onSpreadChanged: setSpread, onCloseHome: onClose,
                                    startsSpread: startsSpread, inbox: inbox)
                    .padding(.horizontal, spread ? 18 : 10)
                    .padding(.top, spread ? 0 : 4)
                    .padding(.bottom, spread ? 18 : 0)
                    .frame(maxWidth: spread ? NotchHomeLayout.spreadContentWidth : .infinity)
                    .opacity(spread || page == .ideas ? 1 : 0)
                    .scaleEffect(spread || page == .ideas ? 1 : 0.94)
                    .allowsHitTesting(spread || page == .ideas)
                    .accessibilityHidden(!(spread || page == .ideas))
                if !spread, page == .mates {
                    NotchMatesInboxCard(companionManager: companionManager, inbox: inbox)
                        .padding(.horizontal, 10).padding(.top, 4)
                        .transition(.scale(scale: 0.3, anchor: .leading).combined(with: .opacity))
                }
                if !spread, page == .usage {
                    usageCard
                        .padding(.horizontal, 10).padding(.top, 4)
                        .transition(.scale(scale: 0.3, anchor: .trailing).combined(with: .opacity))
                }
            }
        case .mates:
            ScrollView {
                NotchHomeTab(companionManager: companionManager, permissionGuide: .shared, floats: true)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(DS.Colors.surface1.opacity(0.7)))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.06)))
            .padding(.horizontal, 28)
            .padding(.top, 14)
            .padding(.bottom, 10)
        }
    }

    private func setSpread(_ value: Bool) {
        guard spread != value else { return }
        spread = value
        onSpreadChanged(value)
    }

    // MARK: Bottom pills

    private var bottomBand: some View {
        HStack(spacing: 8) {
            // The talk hint gives way first when the row runs out of room.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    talkHint
                    if showsUsagePill { usagePill }
                }
                if showsUsagePill { usagePill } else { talkHint }
            }
            .layoutPriority(-1)
            Spacer(minLength: 8)
            sectionSwitch
            iconPill("gearshape", label: "Settings") {
                companionManager.openDesktopWindow(section: .settings)
            }
            .keyboardShortcut("3", modifiers: .command)
            // The buddy cursor's dock: launch it beside the pointer or park it here.
            NotchCursorDock(companionManager: companionManager, homePill: true)
                .accessibilityIdentifier("notch-home-cursor-dock")
            Button {
                showsAbout.toggle()
            } label: {
                Image(systemName: "ellipsis")
                    .accessibilityLabel(SetupLocalization.text("About & help"))
            }
            .buttonStyle(NotchHomePillStyle(round: true))
            .help(SetupLocalization.text("About & help"))
            .disclosureSound(showsAbout, .popover)
            .popover(isPresented: $showsAbout, arrowEdge: .bottom) {
                NotchAboutContent(onQuit: { showsAbout = false })
                    .onAppear { companionManager.setNotchAboutPopoverPresented(true) }
                    .onDisappear { companionManager.setNotchAboutPopoverPresented(false) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
    }

    private var talkHint: some View {
        Text(SetupLocalization.format("%@ to talk", companionManager.talkShortcutOption.keyCapsuleLabels
            .map { KeyCapSymbols.symbol(for: $0) }.joined()))
            .font(DS.Fonts.caption.weight(.medium))
            .foregroundStyle(DS.Colors.textTertiary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Capsule(style: .continuous).fill(DS.Colors.surface1))
            .accessibilityHidden(true)
    }

    private func motion(_ animation: Animation) -> Animation? {
        reducesMotion || reducesNotchMotion ? nil : animation
    }
}

/// The capsule pills along the home's bottom edge.
struct NotchHomePillStyle: ButtonStyle {
    var round = false

    func makeBody(configuration: Configuration) -> some View {
        NotchHomePill(configuration: configuration, round: round)
    }

    private struct NotchHomePill: View {
        let configuration: ButtonStyle.Configuration
        let round: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(DS.Fonts.control.weight(.medium))
                .foregroundStyle(DS.Colors.textPrimary.opacity(0.9))
                .padding(.horizontal, round ? 0 : 14)
                .frame(minWidth: round ? 32 : nil, minHeight: 32)
                .background(Capsule(style: .continuous)
                    .fill(hovered || configuration.isPressed ? DS.Colors.surface3 : DS.Colors.surface1))
                .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.06)))
                .contentShape(Capsule())
                .onHover { hovered = $0 }
                .pointerCursor()
        }
    }
}

/// A faint dot grid, the home's only texture.
struct NotchDotGrid: View {
    let color: Color
    var spacing: CGFloat = 16
    var radius: CGFloat = 0.9

    var body: some View {
        Canvas { context, size in
            var dots = Path()
            var y = spacing / 2
            while y < size.height {
                var x = spacing / 2
                while x < size.width {
                    dots.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                    x += spacing
                }
                y += spacing
            }
            context.fill(dots, with: .color(color))
        }
        .allowsHitTesting(false)
    }
}

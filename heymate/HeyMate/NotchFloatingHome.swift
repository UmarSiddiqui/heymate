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
    static let restingSize = CGSize(width: 780, height: 500)
    static let usageWidth: CGFloat = 320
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
        // A see-through dim: the screen stays visible, the home still reads.
        LinearGradient(colors: [.black.opacity(0.64), .black.opacity(0.5)],
                       startPoint: .top, endPoint: .bottom)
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

    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var sizing: NotchHomeSizing
    /// Height of the strip the hardware notch covers. Zero when floating.
    let topInset: CGFloat
    /// Width the corner pills keep clear around the hardware notch.
    let notchWidth: CGFloat
    var onClose: () -> Void = {}
    var onSpreadChanged: (Bool) -> Void = { _ in }
    var startsSpread = false
    @ObservedObject var inbox: MateInboxStore = .shared

    @AppStorage(NotchUsageStore.reduceMotionKey) private var reducesNotchMotion = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var section: Section = .today
    @State private var spread = false
    @State private var showsAbout = false

    private var docked: Bool { topInset > 0 }

    var body: some View {
        VStack(spacing: 0) {
            topBand
            if !spread {
                greeting
                    .padding(.top, docked ? 2 : 8)
                    .transition(.opacity)
            }
            sectionContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !spread {
                bottomBand.transition(.opacity)
            }
        }
        .frame(width: sizing.size.width, height: sizing.size.height)
        // A solid black panel that reads as the notch itself growing; the
        // spread deck has no panel and uses the whole dimmed screen.
        .background {
            if !spread {
                homePanel.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.companionMotionSuppressed, reducesNotchMotion)
        .environment(\.layoutDirection, SetupLocalization.isRightToLeft ? .rightToLeft : .leftToRight)
        .animation(motion(.easeOut(duration: 0.2)), value: spread)
        .animation(motion(.easeOut(duration: 0.2)), value: section)
        .onChange(of: section) { _, current in
            if current != .today, spread { setSpread(false) }
        }
        .accessibilityIdentifier("notch-home")
    }

    // MARK: Corner pills

    private var topBand: some View {
        HStack(spacing: 8) {
            if spread {
                Spacer()
            } else {
                sectionSwitch
                Spacer(minLength: notchWidth + 24)
                iconPill("gearshape", label: "Settings") {
                    companionManager.openDesktopWindow(section: .settings)
                }
                .keyboardShortcut("3", modifiers: .command)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: max(topInset, 44))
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

    /// AI usage, folded into the bottom of the main card when any provider is on.
    private var usageFooter: AnyView? {
        NotchUsageStore.shared.displayedProviders.isEmpty ? nil
            : AnyView(NotchUsageStrip(companionManager: companionManager))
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
            NotchTodayProposals(companionManager: companionManager, floating: true, standaloneCard: true,
                                onSpreadChanged: setSpread, onCloseHome: onClose,
                                startsSpread: startsSpread, heroFooter: spread ? nil : usageFooter, inbox: inbox)
                .padding(.horizontal, spread ? 18 : 28)
                .padding(.top, spread ? 0 : 14)
                .padding(.bottom, spread ? 18 : 10)
                .frame(maxWidth: spread ? NotchHomeLayout.spreadContentWidth : .infinity)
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
            // The buddy cursor's dock: launch it beside the pointer or park it here.
            NotchCursorDock(companionManager: companionManager, homePill: true)
                .accessibilityIdentifier("notch-home-cursor-dock")
            Spacer()
            Text(SetupLocalization.format("%@ to talk", companionManager.talkShortcutOption.keyCapsuleLabels
                .map { KeyCapSymbols.symbol(for: $0) }.joined()))
                .font(DS.Fonts.caption.weight(.medium))
                .foregroundStyle(DS.Colors.textTertiary)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule(style: .continuous).fill(DS.Colors.surface1))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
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

/// One row of AI usage for the main card: a ring and what is left for each
/// provider that is switched on. Click for the full usage view.
struct NotchUsageStrip: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var store = NotchUsageStore.shared
    @State private var showsDetail = false

    var body: some View {
        Button {
            showsDetail.toggle()
        } label: {
            HStack(spacing: 14) {
                Text(SetupLocalization.text("AI usage"))
                    .font(DS.Fonts.micro.weight(.semibold))
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                ForEach(store.displayedProviders.prefix(4), id: \.rawValue) { provider in
                    chip(provider)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(DS.Colors.paperInkSecondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .disclosureSound(showsDetail, .popover)
        .popover(isPresented: $showsDetail, arrowEdge: .bottom) {
            NotchUsageView(companionManager: companionManager, floating: true)
                .frame(width: 320, height: 360)
        }
        .accessibilityLabel(SetupLocalization.text("AI usage"))
        .accessibilityHint(SetupLocalization.text("Shows usage for each AI plan"))
    }

    private func chip(_ provider: NotchUsageProvider) -> some View {
        let window = store.headline(provider)
        let used = window?.fraction
        let low = (used ?? 0) >= 0.8
        return HStack(spacing: 5) {
            ZStack {
                Circle().stroke(DS.Colors.paperRule, lineWidth: 2.5)
                if let used {
                    Circle()
                        .trim(from: 0, to: max(0.02, 1 - used))
                        .stroke(low ? DS.Colors.destructive : companionManager.themeColor,
                                style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: 13, height: 13)
            Text(provider.name)
                .foregroundStyle(DS.Colors.paperInk)
            Text(window.map { used == nil ? $0.headline() : $0.headline(remaining: true) + " " + SetupLocalization.text("left") }
                 ?? SetupLocalization.text("—"))
                .foregroundStyle(DS.Colors.paperInkSecondary)
                .monospacedDigit()
        }
        .font(DS.Fonts.micro)
        .lineLimit(1)
    }
}

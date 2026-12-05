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
    static let restingSize = CGSize(width: 1240, height: 600)
    /// The black panel itself, hanging from the notch with the job deck in it.
    static let panelWidth: CGFloat = 780
    static let panelHeight: CGFloat = 560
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
/// sit beside the hardware notch, and Today's suggestions are the one hero
/// card. Mates and usage hang beside it as notes; settings sit below.
struct NotchUnifiedHome: View {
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
    @State private var spread = false
    /// The ideas gallery is showing in place of the job deck.
    @State private var showsIdeas = false
    @State private var showsAbout = false
    @State private var showsUsage = false
    @ObservedObject private var usageStore = NotchUsageStore.shared

    private var docked: Bool { topInset > 0 }

    private var panelWidth: CGFloat { spread ? sizing.size.width : min(NotchHomeLayout.panelWidth, sizing.size.width) }
    private var panelHeight: CGFloat { spread ? sizing.size.height : min(NotchHomeLayout.panelHeight, sizing.size.height) }

    var body: some View {
        VStack(spacing: 0) {
            topBand
            sectionContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: panelWidth, height: panelHeight)
        .overlay(alignment: .bottom) {
            if !spread { bottomBand.transition(.opacity) }
        }
        // A solid black panel that reads as the notch itself growing; the
        // spread gallery has no panel and uses the whole dimmed screen.
        .background {
            if !spread { homePanel.transition(.opacity) }
        }
        .frame(width: sizing.size.width, height: sizing.size.height, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.companionMotionSuppressed, reducesNotchMotion)
        .environment(\.layoutDirection, SetupLocalization.isRightToLeft ? .rightToLeft : .leftToRight)
        .animation(motion(.easeOut(duration: 0.2)), value: spread)
        .onAppear {
            if startsSpread { showsIdeas = true }
            if startsOnUsage { showsUsage = true }
        }
        .accessibilityIdentifier("notch-home")
    }

    // MARK: Top

    /// Open the app and Settings sit in the corners beside the notch.
    private var topBand: some View {
        HStack {
            iconPill("arrow.up.left.and.arrow.down.right", label: "Open HeyMate") {
                companionManager.openDesktopWindow()
            }
            .accessibilityIdentifier("notch-home-open-app")
            Spacer(minLength: notchWidth)
            iconPill("gearshape", label: "Settings") {
                companionManager.openDesktopWindow(section: .settings)
            }
            .keyboardShortcut("3", modifiers: .command)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .frame(height: spread ? max(topInset, 44) : max(topInset, 12) + 30, alignment: .top)
        .opacity(spread ? 0 : 1)
        .allowsHitTesting(!spread)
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
                NotchDotGrid(color: Color.white.opacity(0.13), spacing: 18, radius: 1)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                                      bottomTrailingRadius: radius, topTrailingRadius: top, style: .continuous))
            }
            .overlay {
                UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                       bottomTrailingRadius: radius, topTrailingRadius: top, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07))
            }
            .shadow(color: .black.opacity(0.55), radius: 40, y: 30)
    }

    private func iconPill(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(DS.Glyph.small)
                .foregroundStyle(Color(hex: "#D4D4D8"))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color(hex: "#161618")))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.12)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .help(SetupLocalization.text(label))
        .accessibilityLabel(SetupLocalization.text(label))
    }

    // MARK: Greeting line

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

    // MARK: Content

    @ViewBuilder
    private var sectionContent: some View {
        if showsIdeas {
            // Every idea dealt out at once; Stack puts them back in the deck.
            NotchTodayProposals(companionManager: companionManager, floating: true, standaloneCard: true,
                                onSpreadChanged: { spreading in
                                    setSpread(spreading)
                                    if !spreading { showsIdeas = false }
                                },
                                onCloseHome: onClose, startsSpread: true, inbox: inbox)
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
                .frame(maxWidth: NotchHomeLayout.spreadContentWidth)
                .transition(.opacity)
        } else {
            NotchJobDeck(companionManager: companionManager, inbox: inbox, onSeeAllIdeas: { showsIdeas = true })
                .padding(.bottom, 18)
                .transition(.opacity)
        }
    }

    private func setSpread(_ value: Bool) {
        guard spread != value else { return }
        spread = value
        onSpreadChanged(value)
    }

    // MARK: Bottom

    /// Usage on the left and the buddy and help on the right; the deck's
    /// pager sits between them in the middle.
    private var bottomBand: some View {
        HStack(spacing: 8) {
            if !usageStore.idleProviders(at: .now).isEmpty {
                Button { showsUsage.toggle() } label: {
                    NotchCompactUsage()
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(Capsule().fill(Color(hex: "#161618")))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help(SetupLocalization.text("AI usage"))
                .accessibilityLabel(SetupLocalization.text("AI usage"))
                .disclosureSound(showsUsage, .popover)
                .popover(isPresented: $showsUsage, arrowEdge: .bottom) {
                    NotchUsageView(companionManager: companionManager, floating: true, onPaper: true)
                        .padding(.vertical, 6)
                        .frame(width: 380)
                        .background(DS.Colors.paper)
                        .environment(\.colorScheme, .light)
                        .accessibilityIdentifier("notch-home-usage-card")
                }
            }
            Spacer(minLength: 8)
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
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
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

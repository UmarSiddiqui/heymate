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

nonisolated enum NotchHomeCard: String {
    case mates, today, usage, combined

    static let columns: [Self] = [.mates, .today, .usage]

    static let minimumHeight: CGFloat = 116
    static let gap: CGFloat = 12
    static let notchGap: CGFloat = 22
    static let wingDrop: CGFloat = 26
    private static let maximumWorkspaceWidth: CGFloat = 1020
    static let standardCardWidth = (maximumWorkspaceWidth - 2 * gap) / CGFloat(columns.count)

    static func top(below notch: CGRect, in screen: CGRect) -> CGFloat {
        min(notch.minY, screen.maxY) - notchGap
    }

    static func frames(below notch: CGRect, in screen: CGRect) -> [CGRect] {
        let width = min(maximumWorkspaceWidth, screen.width - 2 * gap)
        let top = Self.top(below: notch, in: screen)
        let height = min(300, top - screen.minY - gap - wingDrop)
        guard width >= 630, height >= minimumHeight else { return [] }
        let cardWidth = (width - 2 * gap) / 3
        let left = max(screen.minX + gap, min(notch.midX - width / 2, screen.maxX - gap - width))
        return columns.indices.map { index in
            let drop = columns[index] == .today ? 0 : wingDrop
            return CGRect(x: left + CGFloat(index) * (cardWidth + gap), y: top - height - drop,
                          width: cardWidth, height: height)
        }
    }

    static func expandedDetailFrame(_ frame: CGRect, height: CGFloat, in screen: CGRect) -> CGRect {
        let fittedHeight = min(height, frame.maxY - screen.minY - gap)
        return CGRect(x: frame.minX, y: frame.maxY - fittedHeight, width: frame.width, height: fittedHeight)
    }

    static let todaySidecarMinimumWidth: CGFloat = 580
    private static let minimumUsageWidthBesidePlan: CGFloat = 250

    static func showingTodayPlan(in frames: [CGRect], screen: CGRect) -> [CGRect] {
        guard frames.count == columns.count else { return frames }
        var adjusted = frames
        let today = frames[1]
        let usage = frames[2]
        let room = max(0, screen.maxX - gap - usage.maxX)
        let availableUsageWidth = max(0, usage.width - minimumUsageWidthBesidePlan)
        let requiredExtension = todaySidecarMinimumWidth - today.width
        let extensionWidth = min(today.width + gap, max(room, requiredExtension))
        if extensionWidth >= requiredExtension, extensionWidth <= room + availableUsageWidth {
            adjusted[1].size.width += extensionWidth
            adjusted[2].origin.x += extensionWidth
            adjusted[2].size.width -= max(0, extensionWidth - room)
            adjusted[1] = expandedDetailFrame(adjusted[1], height: 420, in: screen)
        } else {
            adjusted[1] = expandedDetailFrame(today, height: 550, in: screen)
        }
        return adjusted
    }

    static func launchFrame(for card: CGRect, from notch: CGRect) -> CGRect {
        CGRect(x: notch.midX - card.width / 2, y: notch.minY - card.height,
               width: card.width, height: card.height)
    }

    static func compactFrame(below notch: CGRect, in screen: CGRect) -> CGRect {
        let width = min(390, max(1, screen.width - 2 * gap))
        let top = Self.top(below: notch, in: screen)
        let height = min(540, max(1, top - screen.minY - gap))
        let left = max(screen.minX + gap, min(notch.midX - width / 2, screen.maxX - gap - width))
        return CGRect(x: left, y: top - height, width: width, height: height)
    }
}

// The notch joins only the center card. Side cards remain separate surfaces.
nonisolated struct NotchHomeDock {
    let anchor: CGRect
    let card: CGRect

    func path(in screen: CGRect) -> Path {
        let startX = anchor.midX - screen.minX
        let endHalf = min(card.width * 0.24, 64)
        let endInset = min(card.width / 2, endHalf + 16)
        let endX = min(max(anchor.midX, card.minX + endInset), card.maxX - endInset) - screen.minX
        let startY = screen.maxY - anchor.minY - 7
        let endY = screen.maxY - card.maxY + 1
        let middleY = (startY + endY) / 2
        let startHalf = min(anchor.width * 0.46, 92)
        return Path { path in
            path.move(to: CGPoint(x: startX - startHalf, y: startY))
            path.addCurve(to: CGPoint(x: endX - endHalf, y: endY),
                          control1: CGPoint(x: startX - startHalf * 0.66, y: middleY),
                          control2: CGPoint(x: endX - endHalf * 0.60, y: middleY))
            path.addLine(to: CGPoint(x: endX + endHalf, y: endY))
            path.addCurve(to: CGPoint(x: startX + startHalf, y: startY),
                          control1: CGPoint(x: endX + endHalf * 0.60, y: middleY),
                          control2: CGPoint(x: startX + startHalf * 0.66, y: middleY))
            path.closeSubpath()
        }
    }
}

struct NotchFocusBackdrop: View {
    let screen: CGRect
    let dock: NotchHomeDock?

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [.black.opacity(0.67), .black.opacity(0.55)],
                           startPoint: .top, endPoint: .bottom)
            if let dock {
                dock.path(in: screen).fill(.black)
            }
        }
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

struct NotchFloatingHomeCard: View {
    let card: NotchHomeCard
    @ObservedObject var companionManager: CompanionManager
    var plansBesideGallery = false
    @AppStorage(NotchUsageStore.reduceMotionKey) private var reducesNotchMotion = false
    @State private var compactCard: NotchHomeCard = .today
    var onClose: () -> Void = {}
    var onUsageDetailChanged: (Bool) -> Void = { _ in }
    var onTodayDetailChanged: (Bool) -> Void = { _ in }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Group {
            switch card {
            case .usage: usage
            case .today: today
            case .mates: mates()
            case .combined: compactWorkspace
            }
        }
        .background {
            if card != .today {
                shape.fill(DS.Colors.surface1)
                shape.fill(.linearGradient(colors: [companionManager.themeColor.opacity(0.16), .clear],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .overlay { if card != .today { shape.strokeBorder(DS.Colors.borderSubtle) } }
        .clipShape(shape)
        .environment(\.companionMotionSuppressed, reducesNotchMotion)
        .accessibilityIdentifier("notch-floating-\(card.rawValue)")
    }

    private var today: some View {
        NotchTodayProposals(companionManager: companionManager, floating: true, standaloneCard: true,
                            plansBesideGallery: plansBesideGallery,
                            onDetailChanged: onTodayDetailChanged)
    }

    private func mates(isVisible: Bool = true) -> some View {
        let shelf = companionManager.notchFileShelf
        return ScrollViewReader { scroll in
            ScrollView {
                NotchHomeTab(companionManager: companionManager, permissionGuide: .shared, floats: true, shelfIsVisible: isVisible)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .onReceive(shelf.$pending) { files in
                if isVisible, !files.isEmpty { scroll.scrollTo(NotchHomeTab.fileShelfID, anchor: .top) }
            }
            .onChange(of: isVisible) { _, shown in
                if shown, !shelf.pending.isEmpty { scroll.scrollTo(NotchHomeTab.fileShelfID, anchor: .top) }
            }
        }
    }

    private var compactWorkspace: some View {
        VStack(spacing: 8) {
            HStack {
                Picker(SetupLocalization.text("Workspace cards"), selection: $compactCard) {
                    Text(SetupLocalization.text("Today")).tag(NotchHomeCard.today)
                    Text(SetupLocalization.text("Mates")).tag(NotchHomeCard.mates)
                    Text(SetupLocalization.text("AI usage")).tag(NotchHomeCard.usage)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("notch-card-picker")
                closeButton
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)

            ZStack(alignment: .top) {
                compactPane(.today) { today }
                compactPane(.mates) { mates(isVisible: compactCard == .mates) }
                compactPane(.usage) { usageDetails(isVisible: compactCard == .usage) }
            }
        }
        .onReceive(companionManager.notchFileShelf.$pending) { files in
            if !files.isEmpty { compactCard = .mates }
        }
    }

    private func compactPane<Content: View>(_ pane: NotchHomeCard, @ViewBuilder content: () -> Content) -> some View {
        let selected = compactCard == pane
        return content()
            .opacity(selected ? 1 : 0)
            .disabled(!selected)
            .allowsHitTesting(selected)
            .accessibilityHidden(!selected)
    }

    private func usageDetails(isVisible: Bool = true) -> some View {
        NotchUsageView(companionManager: companionManager, floating: true, isVisible: isVisible,
                       onDetailChanged: onUsageDetailChanged)
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark").font(DS.Glyph.small).dsIconHitArea(24)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(SetupLocalization.text("Close floating cards"))
        .keyboardShortcut(.cancelAction)
    }

    private var usage: some View {
        VStack(spacing: 0) {
            HStack {
                DSSectionLabel(title: SetupLocalization.text("AI usage"))
                Spacer()
                closeButton
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            usageDetails()
        }
        .environment(\.layoutDirection, SetupLocalization.isRightToLeft ? .rightToLeft : .leftToRight)
    }
}

//
//  ChatReelView.swift
//  HeyMate
//
//  Draws a `ChatReel` in the chat: the verdict on a taped paper note with the
//  runner-up tilted behind it and a stamp, then a dashed hand-drawn line down
//  the reply with a stop at each point. A stop is a polaroid of a real photo
//  (found by `ExplainerPhotoFinder`, the same finder drawings use) or a sketch
//  card, with a few words of ink on it. Tapping a stop opens its one-line
//  detail. Follow-up buttons send their words as the next message.
//

import SwiftUI

struct ChatReelView: View {
    let reel: ChatReel
    @Environment(\.chatReplyAction) private var chatReplyAction
    @State private var openStops: Set<Int> = []

    static let gutter: CGFloat = 58

    /// A detail or note may carry a [link](url) or **bold**: show the link,
    /// never its markdown.
    static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if reel.verdict != nil || reel.runnerUp != nil {
                header.padding(.bottom, 22)
            }
            ForEach(Array(reel.items.enumerated()), id: \.offset) { index, item in
                row(item, index: index, isLast: index == reel.items.count - 1)
            }
            if !reel.next.isEmpty {
                WrappingRowLayout(spacing: 8) {
                    ForEach(Array(reel.next.enumerated()), id: \.offset) { index, next in
                        Button(next.label) { chatReplyAction?(.send(next.ask)) }
                            .dsCapsuleButtonStyle(index == 0 ? .primary : .secondary)
                            .disabled(chatReplyAction == nil)
                    }
                }
                .padding(.leading, Self.gutter + 12)
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: 580, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    // MARK: Header

    private var header: some View {
        ZStack(alignment: .topLeading) {
            if let runnerUp = reel.runnerUp {
                ChatReelRunnerUp(runnerUp: runnerUp) {
                    if let ask = runnerUp.ask { chatReplyAction?(.send(ask)) }
                }
                .padding(.leading, 210)
                .padding(.top, 26)
            }
            if let verdict = reel.verdict {
                ChatReelVerdictNote(verdict: verdict)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            if let verdict = reel.verdict, let stamp = verdict.stamp {
                ChatReelStamp(text: stamp, sub: verdict.stampSub)
                    .offset(x: -4, y: reel.runnerUp == nil ? 8 : 96)
            }
        }
        .padding(.top, 10)
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ item: ChatReel.Item, index: Int, isLast: Bool) -> some View {
        switch item {
        case .stop(let stop):
            ChatReelRow(drawsSpine: !isLast, spineTop: 40, wobble: index.isMultiple(of: 2) ? 6 : -6) {
                ChatReelBadge(text: stop.badge, isLast: isLast)
            } content: {
                ChatReelStopView(stop: stop, tilt: index.isMultiple(of: 2) ? -1.1 : 1.1,
                                 isOpen: openStops.contains(index)) {
                    if openStops.contains(index) { openStops.remove(index) } else { openStops.insert(index) }
                }
            }
        case .link(let link):
            ChatReelRow(drawsSpine: !isLast, spineTop: 0, wobble: index.isMultiple(of: 2) ? 5 : -5) {
                // The line runs on past rows with no badge.
                Color.clear.frame(width: 1, height: 1)
            } content: {
                HStack(spacing: 10) {
                    ChatReelIcon(name: link.icon, size: 18)
                    Text(link.text).font(DrawingHand.font(size: 20)).foregroundStyle(DS.Colors.textPrimary)
                }
                .padding(.vertical, 8)
            }
        case .bars(let bars):
            ChatReelRow(drawsSpine: !isLast, spineTop: 0, wobble: 5) {
                // The line runs on past rows with no badge.
                Color.clear.frame(width: 1, height: 1)
            } content: {
                ChatReelBarsView(bars: bars)
            }
        case .note(let note):
            ChatReelRow(drawsSpine: !isLast, spineTop: 0, wobble: -5) {
                // The line runs on past rows with no badge.
                Color.clear.frame(width: 1, height: 1)
            } content: {
                Text(Self.inline(note))
                    .font(DrawingHand.font(size: 20))
                    .foregroundStyle(DS.Colors.paperInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(DS.Colors.notepad)
                    .rotationEffect(.degrees(-1.5))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    .padding(.vertical, 4)
            }
        }
    }
}

// MARK: - Row with the dashed line

private struct ChatReelRow<Badge: View, Content: View>: View {
    var drawsSpine: Bool
    /// Where the line starts below the row's top (under its badge).
    var spineTop: CGFloat
    var wobble: CGFloat
    @ViewBuilder var badge: Badge
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            badge
                .frame(width: ChatReelView.gutter, alignment: .top)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(alignment: .top) {
                    if drawsSpine {
                        ChatReelSpine(wobble: wobble)
                            .stroke(DS.Colors.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [1.5, 7]))
                            .frame(width: 24)
                            .padding(.top, spineTop)
                    }
                }
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 16)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A hand-drawn vertical line that leans a little one way and back.
struct ChatReelSpine: Shape {
    var wobble: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addCurve(to: CGPoint(x: rect.midX, y: rect.maxY),
                      control1: CGPoint(x: rect.midX - wobble, y: rect.minY + rect.height * 0.33),
                      control2: CGPoint(x: rect.midX + wobble, y: rect.minY + rect.height * 0.66))
        return path
    }
}

private struct ChatReelBadge: View {
    let text: String?
    let isLast: Bool
    var body: some View {
        Text(text ?? "•")
            .font(DrawingHand.font(size: text == nil ? 22 : 17))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.7)
            .foregroundStyle(isLast ? Color.black : DS.Colors.paperInk)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .frame(minWidth: 40, minHeight: 34)
            .background(Capsule().fill(isLast ? DS.Colors.accent : DS.Colors.paper))
            .frame(maxWidth: ChatReelView.gutter)
    }
}

// MARK: - Verdict, runner-up, stamp

private struct ChatReelVerdictNote: View {
    let verdict: ChatReel.Verdict
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verdict.title)
                .font(DrawingHand.font(size: 30))
                .foregroundStyle(DS.Colors.paperInk)
                .fixedSize(horizontal: false, vertical: true)
            ChatReelUnderline()
                .stroke(DS.Colors.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: 170, height: 8)
            if let sub = verdict.sub {
                Text(sub)
                    .font(DrawingHand.font(size: 18))
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: 330, alignment: .leading)
        .background(DS.Colors.paper)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(hex: "#FAECAA").opacity(0.8))
                .frame(width: 72, height: 18)
                .rotationEffect(.degrees(3))
                .offset(y: -9)
        }
        .rotationEffect(.degrees(-2))
        .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct ChatReelRunnerUp: View {
    let runnerUp: ChatReel.RunnerUp
    let onAsk: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(runnerUp.title).font(DrawingHand.font(size: 22)).foregroundStyle(DS.Colors.paperInkSecondary)
            if let sub = runnerUp.sub {
                Text(sub).font(DrawingHand.font(size: 16)).foregroundStyle(DS.Colors.paperInkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if runnerUp.ask != nil {
                Button(action: onAsk) {
                    Text("draw this one")
                        .font(DrawingHand.font(size: 15))
                        .foregroundStyle(DS.Colors.paperInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 2)
                        .overlay(Capsule().stroke(DS.Colors.paperInkSecondary, lineWidth: 1.2))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.leading, 140)
        .padding(.trailing, 14)
        .padding(.vertical, 12)
        .frame(width: 290, alignment: .leading)
        .background(DS.Colors.paperShade)
        .rotationEffect(.degrees(4))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
    }
}

private struct ChatReelStamp: View {
    let text: String
    let sub: String?
    var body: some View {
        VStack(spacing: -2) {
            Text(text).font(DrawingHand.font(size: 28))
            if let sub { Text(sub).font(DrawingHand.font(size: 15)) }
        }
        .foregroundStyle(DS.Colors.accent)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(width: 78, height: 78)
        .background(Circle().fill(DS.Colors.background))
        .overlay(Circle().stroke(DS.Colors.accent, lineWidth: 3))
        .rotationEffect(.degrees(-12))
    }
}

struct ChatReelUnderline: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 2, y: rect.midY + 2))
        path.addCurve(to: CGPoint(x: rect.maxX - 2, y: rect.midY - 1),
                      control1: CGPoint(x: rect.width * 0.3, y: rect.minY),
                      control2: CGPoint(x: rect.width * 0.6, y: rect.maxY))
        return path
    }
}

// MARK: - A stop

private struct ChatReelStopView: View {
    let stop: ChatReel.Stop
    let tilt: Double
    let isOpen: Bool
    let onTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(stop.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(DS.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let tag = stop.tag {
                    Text(tag).font(DrawingHand.font(size: 18)).foregroundStyle(DS.Colors.accentText)
                }
            }
            Button(action: onTap) { polaroid }
                .buttonStyle(.plain)
                .allowsHitTesting(stop.detail != nil)
                .accessibilityLabel(stop.title + (stop.detail == nil ? "" : (isOpen ? ", hide details" : ", show details")))
            if isOpen, let detail = stop.detail {
                // Details may carry a [link](url): show it as a link, not its markdown.
                Text(ChatReelView.inline(detail))
                    .font(DS.Fonts.body)
                    .foregroundStyle(DS.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .transition(.opacity)
            }
            if !stop.branches.isEmpty {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(stop.branches.enumerated()), id: \.offset) { _, branch in
                        ChatReelBranchView(branch: branch)
                    }
                }
                .padding(.leading, 30)
                .padding(.top, 4)
            }
        }
        .animation(.easeOut(duration: DS.Animation.fast), value: isOpen)
    }

    private var polaroid: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                if let photo = stop.photo {
                    ChatReelPhoto(query: photo, fallbackIcon: stop.sketch)
                } else {
                    ChatReelSketchCard(icon: stop.sketch, title: stop.title)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: stop.photo == nil ? 170 : 250)
            .clipped()
            .overlay {
                // A soft shade under the handwriting keeps it readable on busy photos.
                if stop.photo != nil, !stop.ink.isEmpty {
                    LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0),
                                           .init(color: .clear, location: 0.4),
                                           .init(color: .clear, location: stop.ink.count > 1 ? 0.6 : 1),
                                           .init(color: .black.opacity(stop.ink.count > 1 ? 0.45 : 0), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .overlay { ChatReelInk(labels: stop.ink, onPaper: stop.photo == nil) }
            if stop.caption != nil || stop.photo != nil {
                HStack(alignment: .firstTextBaseline) {
                    // The caption is the stop's insight, so it reads as print, not ink.
                    Text(stop.caption ?? "")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(DS.Colors.paperInk)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    if stop.detail != nil {
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(DS.Colors.paperInkSecondary)
                    }
                }
            }
        }
        .padding(9)
        .background(Color(hex: "#FBF8F1"))
        .rotationEffect(.degrees(tilt))
        .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

private struct ChatReelBranchView: View {
    let branch: ChatReel.Branch
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                if let photo = branch.photo {
                    ChatReelPhoto(query: photo, fallbackIcon: branch.sketch, showsCredit: false)
                } else {
                    ChatReelSketchCard(icon: branch.sketch, title: branch.text)
                }
            }
            .frame(width: 92, height: 92)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color(hex: "#FBF8F1"), lineWidth: 4))
            .shadow(color: .black.opacity(0.45), radius: 8, y: 4)
            Text(branch.text)
                .font(DrawingHand.font(size: 18))
                .foregroundStyle(ChatReelInk.yellow)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 160, alignment: .leading)
        }
    }
}

// MARK: - Ink, sketches, icons

/// A few words of handwriting over a photo or sketch, with a small arrow.
struct ChatReelInk: View {
    let labels: [String]
    let onPaper: Bool
    static let yellow = Color(hex: "#FDE68A")
    static let paperGreen = Color(hex: "#166534")

    var body: some View {
        let color = onPaper ? Self.paperGreen : Self.yellow
        ZStack {
            if let first = labels.first {
                VStack(alignment: .leading, spacing: 0) {
                    label(first, color: color)
                    ChatReelInkArrow()
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 34, height: 26)
                        .padding(.leading, 18)
                        .shadow(color: onPaper ? .clear : .black.opacity(0.6), radius: 2)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if labels.count > 1 {
                label(labels[1], color: color)
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .allowsHitTesting(false)
    }

    private func label(_ text: String, color: Color) -> some View {
        Text(text)
            .font(DrawingHand.font(size: 22))
            .foregroundStyle(color)
            .shadow(color: onPaper ? .clear : .black.opacity(0.75), radius: 2)
            .shadow(color: onPaper ? .clear : .black.opacity(0.45), radius: 6)
            .lineLimit(2)
            .frame(maxWidth: 260, alignment: .leading)
    }
}

struct ChatReelInkArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let tip = CGPoint(x: rect.maxX, y: rect.maxY)
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: tip, control: CGPoint(x: rect.minX + 2, y: rect.maxY))
        path.move(to: CGPoint(x: tip.x - 10, y: tip.y - 7))
        path.addLine(to: tip)
        path.addLine(to: CGPoint(x: tip.x - 9, y: tip.y + 5))
        return path
    }
}

/// A stop with no photo: an icon drawn on cream paper inside a loose ring.
private struct ChatReelSketchCard: View {
    let icon: String?
    let title: String
    var body: some View {
        ZStack {
            DS.Colors.paper
            ZStack {
                Ellipse()
                    .stroke(DS.Colors.paperInk.opacity(0.75), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .frame(width: 112, height: 96)
                    .rotationEffect(.degrees(-8))
                ChatReelIcon(name: icon, size: 46, color: DS.Colors.paperInk)
            }
        }
        .accessibilityLabel("Sketch: \(title)")
    }
}

struct ChatReelIcon: View {
    let name: String?
    var size: CGFloat
    var color: Color = DS.Colors.textPrimary

    var body: some View {
        Image(systemName: ChatReelSketch.symbol(for: name))
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }
}

nonisolated enum ChatReelSketch {
    /// Sketch names the prompt offers, drawn with SF Symbols.
    static let symbols: [String: String] = [
        "car": "car.side", "plane": "airplane", "train": "tram", "boat": "ferry", "bus": "bus",
        "walk": "figure.walk", "bike": "bicycle", "clock": "clock", "timer": "timer",
        "flame": "flame", "pot": "frying.pan", "food": "fork.knife", "knife": "fork.knife", "coffee": "cup.and.saucer",
        "crown": "crown", "column": "building.columns", "leaf": "leaf", "sun": "sun.max", "wind": "wind",
        "rain": "cloud.rain", "bag": "bag", "scale": "scalemass", "battery": "battery.100", "music": "music.note",
        "check": "checkmark", "cross": "xmark", "star": "star", "book": "book", "money": "dollarsign.circle",
        "heart": "heart", "home": "house", "map": "map", "person": "person", "idea": "lightbulb",
        "gear": "gearshape", "phone": "iphone", "laptop": "laptopcomputer", "camera": "camera", "gift": "gift",
        "ticket": "ticket", "bed": "bed.double", "chart": "chart.line.uptrend.xyaxis", "warning": "exclamationmark.triangle",
        "lock": "lock", "mail": "envelope", "calendar": "calendar", "code": "chevron.left.forwardslash.chevron.right",
        "globe": "globe", "search": "magnifyingglass", "flag": "flag", "question": "questionmark"
    ]

    static func symbol(for name: String?) -> String {
        guard let name = name?.lowercased() else { return "scribble" }
        let symbol = symbols[name] ?? name
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil ? "scribble" : symbol
    }
}

// MARK: - Bars

private struct ChatReelBarsView: View {
    let bars: ChatReel.Bars
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(bars.title).font(DrawingHand.font(size: 22)).foregroundStyle(DS.Colors.textPrimary)
            ForEach(Array(bars.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 10) {
                    Text(row.label)
                        .font(DrawingHand.font(size: 18))
                        .foregroundStyle(DS.Colors.textSecondary)
                        .frame(width: 84, alignment: .leading)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Capsule()
                        .fill(row.isBest ? DS.Colors.accent : DS.Colors.textTertiary.opacity(0.6))
                        .frame(width: max(12, 240 * row.amount), height: 10)
                        .rotationEffect(.degrees(-0.6))
                    Text(row.value)
                        .font(DrawingHand.font(size: 20))
                        .foregroundStyle(row.isBest ? DS.Colors.textPrimary : DS.Colors.textSecondary)
                        .padding(.horizontal, 6)
                        .overlay {
                            if row.isBest {
                                Ellipse()
                                    .stroke(ChatReelInk.yellow, lineWidth: 2)
                                    .rotationEffect(.degrees(-3))
                                    .padding(-3)
                            }
                        }
                }
            }
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Photos

/// A real photo for a query, the way drawings find theirs. While it loads, or
/// if nothing is found, the frame shows a sketch instead of a broken image.
struct ChatReelPhoto: View {
    let query: String
    var fallbackIcon: String?
    var showsCredit = true
    @State private var photo: ChatReelPhotoCache.Photo?
    @State private var hasLooked = false

    init(query: String, fallbackIcon: String? = nil, showsCredit: Bool = true) {
        self.query = query
        self.fallbackIcon = fallbackIcon
        self.showsCredit = showsCredit
        // A photo already downloaded shows at once, with no placeholder flash.
        let cached = ChatReelPhotoCache.cached(query)
        _photo = State(initialValue: cached)
        _hasLooked = State(initialValue: cached != nil)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let photo {
                Color.clear.overlay {
                    GeometryReader { frame in
                        let fill = ChatReelPhotoFraming.fill(image: photo.image.size, in: frame.size)
                        Image(nsImage: photo.image).resizable()
                            .frame(width: fill.size.width, height: fill.size.height)
                            .offset(x: fill.origin.x, y: fill.origin.y)
                    }
                }
                .clipped()
                if showsCredit {
                    Text(photo.credit)
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.4)))
                        .padding(6)
                }
            } else {
                placeholder(isLoading: !hasLooked)
            }
        }
        .task(id: query) {
            guard photo == nil else { return }
            photo = await ChatReelPhotoCache.shared.photo(for: query)
            hasLooked = true
        }
        .accessibilityLabel("Photo: \(query)")
    }

    private func placeholder(isLoading: Bool) -> some View {
        ZStack {
            DS.Colors.paperShade
            if isLoading {
                Text(query)
                    .font(DrawingHand.font(size: 16))
                    .foregroundStyle(DS.Colors.paperInkSecondary)
                    .padding(10)
            } else {
                ChatReelIcon(name: fallbackIcon ?? "camera", size: 34, color: DS.Colors.paperInkSecondary)
            }
        }
    }
}

/// Where a photo sits in its frame. It fills the frame like scaledToFill, but
/// a photo taller than its frame keeps its upper part: portraits and statues
/// have their faces there, and a centre crop shows a chin or a torso.
nonisolated enum ChatReelPhotoFraming {
    /// The height, as a share of the photo, that lands in the middle of the
    /// frame when the photo is cut top and bottom.
    static let focus: CGFloat = 0.2

    static func fill(image: CGSize, in frame: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, frame.width > 0, frame.height > 0 else {
            return CGRect(origin: .zero, size: frame)
        }
        let scale = max(frame.width / image.width, frame.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        let x = (frame.width - size.width) / 2
        let y = size.height > frame.height
            ? min(0, max(frame.height - size.height, frame.height / 2 - size.height * focus))
            : (frame.height - size.height) / 2
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

/// Each query is found and downloaded once per launch, so scrolling a chat
/// doesn't search again for every photo. Downloads carry HeyMate's own
/// User-Agent, which Wikimedia asks for.
actor ChatReelPhotoCache {
    struct Photo: @unchecked Sendable {
        let image: NSImage
        let credit: String
    }

    static let shared = ChatReelPhotoCache()
    private final class Box { let photo: Photo; init(_ photo: Photo) { self.photo = photo } }
    nonisolated(unsafe) private static let downloaded = NSCache<NSString, Box>()
    private var found: [String: Photo?] = [:]

    /// A photo already downloaded for this query, if any.
    nonisolated static func cached(_ query: String) -> Photo? {
        downloaded.object(forKey: query.lowercased() as NSString)?.photo
    }

    private var pending: [String: Task<Photo?, Never>] = [:]

    func photo(for query: String) async -> Photo? {
        let key = query.lowercased()
        if let photo = found[key] { return photo }
        if let task = pending[key] { return await task.value }
        let task = Task<Photo?, Never> {
            // An encyclopedia picture or none: a loose stock search can bring
            // back a stranger's face, and a sketch is better than that.
            // "web:" still asks for the wider search.
            let wide = query.lowercased().hasPrefix("web:")
            let found = wide ? await ExplainerPhotoFinder.find(query) : await ExplainerPhotoFinder.wikipediaPicture(query, candidates: 3)
            guard let url = found else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.setValue("HeyMate/1.0 (macOS; chat photos)", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse).map({ 200..<300 ~= $0.statusCode }) ?? true,
                  let image = NSImage(data: data) else { return nil }
            return Photo(image: image, credit: Self.credit(for: url))
        }
        pending[key] = task
        let photo = await task.value
        found[key] = photo
        pending[key] = nil
        if let photo { Self.downloaded.setObject(Box(photo), forKey: key as NSString) }
        return photo
    }

    nonisolated static func credit(for url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host.contains("wikimedia") || host.contains("wikipedia") { return "Wikimedia Commons" }
        if host.contains("openverse") || host.contains("flickr") { return "Openverse" }
        return host.replacingOccurrences(of: "www.", with: "")
    }
}

// MARK: - The folded answer

/// The written answer under a reel, folded until asked for.
struct ChatReelFold<Content: View>: View {
    @Binding var isOpen: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                isOpen.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(isOpen ? "Hide the full answer" : "Read the full answer")
                        .font(DS.Fonts.headline)
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(DS.Colors.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, ChatReelView.gutter + 12)
            if isOpen {
                content
                    .padding(14)
                    .background(ChatReplySurface())
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: DS.Animation.fast), value: isOpen)
    }
}

// MARK: - The notch strip

/// A reel small enough for the notch card: the verdict, then the stops as
/// a row of little polaroids. The last tile opens the whole reel in chat.
struct NotchReelStrip: View {
    let reel: ChatReel
    /// On the cream Mates paper rather than the black notch.
    var onPaper = false
    var onOpen: () -> Void

    private var stops: [ChatReel.Stop] {
        reel.items.compactMap { if case .stop(let stop) = $0 { return stop } else { return nil } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let verdict = reel.verdict {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verdict.title)
                            .font(DrawingHand.font(size: 21))
                            .foregroundStyle(DS.Colors.paperInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let sub = verdict.sub {
                            Text(sub)
                                .font(DrawingHand.font(size: 14))
                                .foregroundStyle(DS.Colors.paperInkSecondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    // On the cream paper the note is a yellow sticky, so it still stands out.
                    .background(onPaper ? DS.Colors.notepad : DS.Colors.paper)
                    .rotationEffect(.degrees(-1.2))
                    .shadow(color: .black.opacity(onPaper ? 0.15 : 0), radius: 3, y: 2)
                    if let stamp = verdict.stamp {
                        VStack(spacing: -3) {
                            Text(stamp).font(DrawingHand.font(size: 17))
                            if let sub = verdict.stampSub { Text(sub).font(DrawingHand.font(size: 10)) }
                        }
                        .foregroundStyle(DS.Colors.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: 42, height: 42)
                        .overlay(Circle().stroke(DS.Colors.accent, lineWidth: 2))
                        .rotationEffect(.degrees(-12))
                    }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(Array(stops.enumerated()), id: \.offset) { index, stop in
                        tile(stop, tilt: index.isMultiple(of: 2) ? -1.5 : 1.5)
                    }
                    Button(action: onOpen) {
                        VStack(spacing: 6) {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 14, weight: .semibold))
                            Text("See it all")
                                .font(DrawingHand.font(size: 15))
                        }
                        .foregroundStyle(onPaper ? DS.Colors.paperInkSecondary : DS.Colors.textSecondary)
                        .frame(width: 70, height: 96)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke((onPaper ? DS.Colors.paperInkSecondary : DS.Colors.textTertiary).opacity(0.6), style: StrokeStyle(lineWidth: 1.2, dash: [3, 4])))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open the whole reel in chat")
                    .accessibilityLabel("Open the whole reel in chat")
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 2)
            }
            // Tilted tiles and their shadows reach past the row.
            .scrollClipDisabled()
        }
        .accessibilityElement(children: .contain)
    }

    private func tile(_ stop: ChatReel.Stop, tilt: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let photo = stop.photo {
                        ChatReelPhoto(query: photo, fallbackIcon: stop.sketch, showsCredit: false)
                    } else {
                        ZStack {
                            DS.Colors.paper
                            ChatReelIcon(name: stop.sketch, size: 30, color: DS.Colors.paperInk)
                        }
                    }
                }
                .frame(width: 128, height: 84)
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    if let ink = stop.ink.first {
                        Text(ink)
                            .font(DrawingHand.font(size: 14))
                            .foregroundStyle(stop.photo == nil ? ChatReelInk.paperGreen : ChatReelInk.yellow)
                            .shadow(color: stop.photo == nil ? .clear : .black.opacity(0.85), radius: 2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .padding(5)
                    }
                }
                if let badge = stop.badge {
                    Text(badge)
                        .font(DrawingHand.font(size: 12))
                        .foregroundStyle(DS.Colors.paperInk)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(DS.Colors.paper))
                        .padding(4)
                }
            }
            .padding(4)
            .background(Color(hex: "#FBF8F1"))
            .rotationEffect(.degrees(tilt))
            .shadow(color: .black.opacity(0.4), radius: 5, y: 3)
            Text(stop.title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(onPaper ? DS.Colors.paperInk : DS.Colors.textPrimary)
                .lineLimit(1)
                .frame(width: 132, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([stop.badge, stop.title, stop.caption].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A reel reply in the Mates messenger: the strip on the cream paper, then
/// the reply's words in a white bubble.
struct MatesReelBubble: View {
    let reel: ChatReel
    let words: String
    var onOpen: () -> Void

    private var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 15, bottomLeadingRadius: 5,
                               bottomTrailingRadius: 15, topTrailingRadius: 15, style: .continuous)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NotchReelStrip(reel: reel, onPaper: true, onOpen: onOpen)
            if !words.isEmpty {
                HStack {
                    Text(ChatReelView.inline(words))
                        .font(DS.Fonts.caption)
                        .foregroundStyle(DS.Colors.paperInk)
                        .lineLimit(5)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(shape.fill(Color.white))
                        .overlay(shape.strokeBorder(DS.Colors.paperRule))
                        .textSelection(.enabled)
                    Spacer(minLength: 40)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

//
//  FileDropMouth.swift
//  HeyMate
//
//  Shake the pointer while dragging a file and the notch drops open into
//  HeyMate's open mouth, hanging from the top of the screen. Drop the file in, and it offers two things to do
//  with it: Chat (attach it to HeyMate's chat) or Share (the Mac share menu).
//  Dropping a file on the notch does the same. It is also the shelf: drop
//  more files in and they stack up, drag any of them back out to another
//  app, and the panel stays put until you close it.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Shake detection

/// Watches system-wide drags. A shake only counts while the drag pasteboard
/// holds files that some app put there during this press.
final class FileDragShakeMonitor {
    var onShake: ((CGPoint) -> Void)?
    var onMouseUp: (() -> Void)?
    var onMouseDown: (() -> Void)?

    private var monitor: Any?
    /// The same detector computer use's take-back uses, a little more eager:
    /// a drag already says the person means it.
    private var detector: PointerShakeDetector = {
        var detector = PointerShakeDetector()
        detector.minimumStroke = 30
        return detector
    }()
    private var pressChangeCount = 0
    private var firedThisPress = false

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let type = event.type
            let time = event.timestamp
            let delta = type == .leftMouseDragged ? CGVector(dx: event.deltaX, dy: event.deltaY) : .zero
            MainThread.run { self?.handle(type, delta: delta, at: time) }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ type: NSEvent.EventType, delta: CGVector, at time: TimeInterval) {
        switch type {
        case .leftMouseDown:
            pressChangeCount = NSPasteboard(name: .drag).changeCount
            detector.reset()
            firedThisPress = false
            onMouseDown?()
        case .leftMouseDragged:
            guard !firedThisPress else { return }
            let board = NSPasteboard(name: .drag)
            guard board.changeCount != pressChangeCount,
                  board.availableType(from: [.fileURL]) != nil else { return }
            if detector.observe(delta, at: time) {
                firedThisPress = true
                detector.reset()
                onShake?(NSEvent.mouseLocation)
            }
        case .leftMouseUp:
            detector.reset()
            onMouseUp?()
        default:
            break
        }
    }
}

// MARK: - Model

final class FileDropMouthModel: ObservableObject {
    enum Phase: Equatable { case waiting, swallowing, swallowed }

    @Published var phase: Phase = .waiting
    @Published var isTargeted = false
    @Published var files: [URL] = []
    @Published var notice: String?
    @Published var height: CGFloat = FileDropMouthController.panelSize.height
    /// The camera housing's height: the panel hangs from the notch, so its
    /// content starts below it.
    @Published var topInset: CGFloat = 0
    /// The shelf layout stays once the first file is in, so more drops
    /// do not bounce the panel back to the big open mouth.
    @Published var shelfOpen = false
}

// MARK: - Controller

final class FileDropMouthController {
    static let enabledKey = "fileShakeToFeedHeyMate"
    nonisolated static let panelSize = CGSize(width: 252, height: 268)
    /// Shelf rows shown before the list scrolls.
    nonisolated static let visibleRows = 4
    nonisolated static let rowHeight: CGFloat = 42

    /// Tall enough for the shelf's rows, up to `visibleRows`, plus the
    /// notch it hangs from.
    nonisolated static func panelHeight(files: Int, hasNotice: Bool, topInset: CGFloat = 0) -> CGFloat {
        guard files > 0 else { return panelSize.height + topInset }
        let rows = CGFloat(min(files, visibleRows))
        let list = rows * rowHeight + (rows - 1) * 4
        return 210 + list + (hasNotice ? 20 : 0) + topInset
    }

    private weak var companionManager: CompanionManager?
    private let monitor = FileDragShakeMonitor()
    private let model = FileDropMouthModel()
    private var panel: FileDropMouthPanel?
    private var shareAnchor = ShareAnchor()
    private var pendingClose: Task<Void, Never>?

    var isShowing: Bool { panel?.isVisible == true }

    func start(manager: CompanionManager) {
        companionManager = manager
        monitor.onShake = { [weak self] point in self?.shakeDetected(at: point) }
        monitor.onMouseUp = { [weak self] in self?.dragEnded() }
        monitor.onMouseDown = { [weak self] in self?.clickedElsewhere() }
        monitor.start()
    }

    /// Opens with the mouth already full: for files dropped on the notch.
    /// With the shelf already out, the files join the ones on it.
    func swallow(_ urls: [URL], near point: CGPoint) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty, companionManager?.hasCompletedOnboarding == true else { return false }
        if !(isShowing && !model.files.isEmpty) { show(near: point) }
        receive(files)
        return true
    }

    private func shakeDetected(at point: CGPoint) {
        guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true,
              companionManager?.hasCompletedOnboarding == true else { return }
        if isShowing, !model.files.isEmpty {
            // The shelf moves to the notch on the pointer's display, keeping
            // what is on it.
            place(near: point, height: { Self.panelHeight(files: model.files.count, hasNotice: model.notice != nil, topInset: $0) })
            return
        }
        guard !isShowing else { return }
        show(near: point)
    }

    private func show(near point: CGPoint) {
        pendingClose?.cancel()
        model.phase = .waiting
        model.files = []
        model.notice = nil
        model.isTargeted = false
        model.shelfOpen = false
        if panel == nil { panel = makePanel() }
        guard let panel else { return }
        place(near: point, height: { Self.panelHeight(files: 0, hasNotice: false, topInset: $0) })
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        HeyMateCue.shared.fire(.panelOpen)
    }

    private func makePanel() -> FileDropMouthPanel {
        let panel = FileDropMouthPanel(
            contentRect: CGRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.title = "HeyMate Drop"
        let host = NSHostingView(rootView: FileDropMouthView(
            model: model,
            mate: { [weak self] in self?.mainMate },
            shareAnchor: shareAnchor,
            onDrop: { [weak self] urls in self?.receive(urls) ?? false },
            onRemove: { [weak self] url in self?.remove(url) },
            onChat: { [weak self] in self?.chat() },
            onShare: { [weak self] in self?.share() },
            onClose: { [weak self] in self?.close() }
        ))
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    private var mainMate: Mate? {
        guard let manager = companionManager else { return nil }
        let id = manager.mateDirectory.defaultMateID
        return manager.mates.first { $0.id == id }
    }

    @discardableResult
    private func receive(_ urls: [URL]) -> Bool {
        let incoming = urls.filter(\.isFileURL)
        guard !incoming.isEmpty else { return false }
        pendingClose?.cancel()
        let merged = Self.shelf(model.files, adding: incoming)
        model.files = merged.files
        model.isTargeted = false
        model.notice = merged.overflow ? "The shelf holds \(MateFileDrop.maximumItems) files." : nil
        resize()
        model.phase = .swallowing
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard let self, model.phase == .swallowing else { return }
            model.phase = .swallowed
            model.shelfOpen = true
            panel?.makeKey()
        }
        return true
    }

    /// Adds files to the shelf once each, newest last, up to the limit.
    nonisolated static func shelf(_ current: [URL], adding urls: [URL]) -> (files: [URL], overflow: Bool) {
        var files = current
        var seen = Set(current.map { $0.standardizedFileURL.path })
        var overflow = false
        for url in urls where seen.insert(url.standardizedFileURL.path).inserted {
            guard files.count < MateFileDrop.maximumItems else { overflow = true; break }
            files.append(url)
        }
        return (files, overflow)
    }

    private func remove(_ url: URL) {
        model.files.removeAll { $0 == url }
        model.notice = nil
        if model.files.isEmpty {
            close()
            return
        }
        resize()
    }

    /// Grows or shrinks with the shelf, keeping its top edge where it is.
    private func resize() {
        let height = Self.panelHeight(files: model.files.count, hasNotice: model.notice != nil, topInset: model.topInset)
        model.height = height
        guard let panel else { return }
        var frame = panel.frame
        let top = frame.maxY
        frame.size.height = height
        frame.origin.y = top - height
        if let screen = panel.screen?.visibleFrame, frame.minY < screen.minY + 8 {
            frame.origin.y = screen.minY + 8
        }
        panel.setFrame(frame, display: true, animate: false)
    }

    private func chat() {
        guard let manager = companionManager, !model.files.isEmpty else { return }
        manager.focusMainHeyMateForShortcut()
        if let problem = manager.handFiles(model.files, toMate: manager.mateDirectory.defaultMateID) {
            model.notice = problem
            if manager.currentChat.draftText?.isEmpty ?? true { return }
        }
        close()
        manager.openDesktopWindow(section: .chat)
    }

    private func share() {
        guard !model.files.isEmpty, let view = shareAnchor.view else { return }
        let picker = NSSharingServicePicker(items: model.files)
        picker.delegate = shareAnchor
        shareAnchor.onFinished = { [weak self] in self?.close() }
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// A drag that ends anywhere but the mouth closes the waiting panel.
    private func dragEnded() {
        guard isShowing, model.phase == .waiting else { return }
        pendingClose?.cancel()
        pendingClose = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, model.phase == .waiting else { return }
            close()
        }
    }

    /// The shelf stays out while it holds files; only the close button,
    /// Escape, Chat or Share put it away.
    private func clickedElsewhere() {}

    func close() {
        pendingClose?.cancel()
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        model.phase = .waiting
        model.files = []
        model.notice = nil
        model.height = Self.panelSize.height + model.topInset
        model.shelfOpen = false
    }

    /// Hangs the panel from the notch of the display the pointer is on.
    private func place(near point: CGPoint, height: (CGFloat) -> CGFloat) {
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen, let panel else { return }
        let notch = Self.notch(on: screen)
        model.topInset = notch.inset
        model.height = height(notch.inset)
        panel.setFrame(Self.frame(notchMidX: notch.midX, screen: screen.frame, height: model.height), display: true)
    }

    /// The camera housing's centre and height. Displays without one get a
    /// notch as tall as the menu bar, centred, like the fake-notch placement.
    private static func notch(on screen: NSScreen) -> (midX: CGFloat, inset: CGFloat) {
        let inset = screen.safeAreaInsets.top
        if NotchLayoutMath.screenHasNotch(topSafeAreaInset: inset),
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            return ((left.maxX + right.minX) / 2, inset)
        }
        let menuBar = NotchLayoutMath.menuBarHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                                    systemThickness: NSStatusBar.system.thickness)
        return (screen.frame.midX, menuBar)
    }

    /// Centred under the notch, its top flush with the screen's top edge, so
    /// the notch looks like it opened down into the mouth.
    nonisolated static func frame(notchMidX: CGFloat, screen: CGRect, height: CGFloat) -> CGRect {
        let width = panelSize.width
        let x = max(screen.minX, min(notchMidX - width / 2, screen.maxX - width))
        let h = min(height, screen.height)
        return CGRect(x: x.rounded(), y: (screen.maxY - h).rounded(), width: width, height: h)
    }
}

/// Takes the keyboard (Escape, Return) without activating HeyMate.
final class FileDropMouthPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The Share button's view, so the share menu opens under it.
final class ShareAnchor: NSObject, NSSharingServicePickerDelegate {
    weak var view: NSView?
    var onFinished: (() -> Void)?

    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if service != nil { onFinished?() }
    }
}

private struct ShareAnchorReader: NSViewRepresentable {
    let anchor: ShareAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { anchor.view = nsView }
}

// MARK: - View

struct FileDropMouthView: View {
    @ObservedObject var model: FileDropMouthModel
    let mate: () -> Mate?
    let shareAnchor: ShareAnchor
    let onDrop: ([URL]) -> Bool
    let onRemove: (URL) -> Void
    let onChat: () -> Void
    let onShare: () -> Void
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(NotchUsageStore.reduceMotionKey) private var reduceNotchMotion = false
    @State private var appeared = false

    private var still: Bool { reduceMotion || reduceNotchMotion }
    private var mouthOpen: Bool { model.phase == .waiting || model.phase == .swallowing || model.isTargeted }
    private var compact: Bool { model.phase == .swallowed || model.shelfOpen }
    private var faceSize: CGFloat { compact ? 52 : 104 }

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                if compact {
                    Text(model.files.count > 1 ? "\(model.files.count) files. What now?" : "Got it. What now?")
                        .font(DS.Fonts.control.weight(.semibold))
                        .foregroundStyle(DS.Colors.textPrimary)
                }
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(DS.Colors.surface3))
                        .foregroundStyle(DS.Colors.textSecondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
                .pointerCursor()
            }

            face
                .frame(height: compact ? 56 : 120)

            if compact {
                shelfList
                if let notice = model.notice {
                    Text(notice).font(DS.Fonts.caption).foregroundStyle(DS.Colors.warningText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    Button(action: onChat) {
                        Label("Chat", systemImage: "bubble.left")
                            .frame(maxWidth: .infinity)
                    }
                    .dsCapsuleButtonStyle(.primary, height: 36)
                    .keyboardShortcut(.defaultAction)
                    Button(action: onShare) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .dsCapsuleButtonStyle(.secondary, height: 36)
                    .background(ShareAnchorReader(anchor: shareAnchor))
                }
            } else {
                VStack(spacing: 3) {
                    Text(model.isTargeted ? "Let go" : "Drop it in")
                        .font(DS.Fonts.control.weight(.semibold))
                        .foregroundStyle(DS.Colors.textPrimary)
                    Text("Drop one file or many. Drag them back out any time.")
                        .font(DS.Fonts.caption)
                        .foregroundStyle(DS.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .padding(.top, 8 + model.topInset)
        .frame(width: FileDropMouthController.panelSize.width - 12, height: model.height - 10)
        .background(
            // Black and square-topped like the notch it drops out of.
            UnevenRoundedRectangle(bottomLeadingRadius: 24, bottomTrailingRadius: 24, style: .continuous)
                .fill(Color.black)
        )
        .overlay(
            // The outline's top edge sits past the screen edge, out of view.
            UnevenRoundedRectangle(bottomLeadingRadius: 24, bottomTrailingRadius: 24, style: .continuous)
                .strokeBorder(model.isTargeted ? DS.Colors.accent : Color.white.opacity(0.07),
                              lineWidth: model.isTargeted ? 1.5 : 1)
                .padding(.top, -3)
        )
        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
        .scaleEffect(x: appeared || still ? 1 : 0.7, y: appeared || still ? 1 : 0.3, anchor: .top)
        .opacity(appeared || still ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .dropDestination(for: URL.self) { urls, _ in onDrop(urls) } isTargeted: { model.isTargeted = $0 }
        .animation(still ? nil : .spring(response: 0.32, dampingFraction: 0.78), value: model.phase)
        .animation(still ? nil : .easeOut(duration: 0.16), value: model.isTargeted)
        .alwaysDarkSurface()
        .onAppear {
            withAnimation(still ? nil : .spring(response: 0.3, dampingFraction: 0.72)) { appeared = true }
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .waiting {
                appeared = false
                withAnimation(still ? nil : .spring(response: 0.3, dampingFraction: 0.72)) { appeared = true }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Drop a file for HeyMate")
    }

    @ViewBuilder private var face: some View {
        let size = faceSize
        ZStack {
            if let mate = mate() {
                MateFaceView(mate: mate, size: size,
                             expression: model.isTargeted ? .attention : (model.phase == .swallowed ? .success : .idle))
            } else {
                Circle().fill(DS.Colors.textPrimary).frame(width: size, height: size)
            }
            // The mouth: open while waiting, wider when a file hovers, shut
            // (the face's own mouth) once the file is in.
            OpenMouth()
                .frame(width: size * (model.isTargeted ? 0.26 : 0.2),
                       height: size * (model.isTargeted ? 0.2 : 0.14))
                .scaleEffect(x: 1, y: mouthOpen ? 1 : 0.05, anchor: .top)
                .opacity(mouthOpen ? 1 : 0)
                .offset(y: size * 0.26)
            if model.phase == .swallowing {
                Image(systemName: "doc.fill")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
                    .modifier(SwallowMotion(still: still, size: size))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var shelfList: some View {
        ScrollView(.vertical) {
            VStack(spacing: 4) {
                ForEach(model.files, id: \.self) { url in
                    ShelfFileRow(url: url, onRemove: { onRemove(url) })
                }
            }
        }
        .scrollIndicators(model.files.count > FileDropMouthController.visibleRows ? .automatic : .never)
        .frame(height: CGFloat(min(model.files.count, FileDropMouthController.visibleRows))
               * FileDropMouthController.rowHeight
               + CGFloat(max(min(model.files.count, FileDropMouthController.visibleRows) - 1, 0)) * 4)
    }
}

/// One file on the shelf: its real icon, name and size. Drag it out to
/// another app; the x takes it off the shelf.
private struct ShelfFileRow: View {
    let url: URL
    let onRemove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundStyle(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(Self.size(of: url))
                    .font(DS.Fonts.micro)
                    .foregroundStyle(DS.Colors.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(DS.Colors.surface3))
                    .foregroundStyle(DS.Colors.textSecondary)
            }
            .buttonStyle(.plain)
            .opacity(hovered ? 1 : 0)
            .accessibilityLabel("Remove \(url.lastPathComponent)")
        }
        .padding(.horizontal, 8)
        .frame(height: FileDropMouthController.rowHeight)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(hovered ? DS.Colors.surface2 : DS.Colors.surface1))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help(url.path)
    }

    static func size(of url: URL) -> String {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey]) else { return "File" }
        if values.isDirectory == true { return "Folder" }
        guard let bytes = values.fileSize else { return "File" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// A cartoon open mouth: a gently curved top lip, a deep round bottom, a
/// row of top teeth and a tongue, with a darker lip line around it all.
private struct OpenMouth: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.2, green: 0.04, blue: 0.07),
                                        Color(red: 0.38, green: 0.08, blue: 0.12)],
                               startPoint: .top, endPoint: .bottom)
                // Top teeth, just under the lip.
                RoundedRectangle(cornerRadius: h * 0.08, style: .continuous)
                    .fill(Color.white)
                    .frame(width: w * 0.64, height: h * 0.24)
                    .offset(y: h * 0.04)
                // Tongue, resting in the bottom of the mouth.
                Ellipse()
                    .fill(Color(red: 0.95, green: 0.45, blue: 0.53))
                    .frame(width: w * 0.66, height: h * 0.62)
                    .offset(y: h * 0.62)
            }
            .frame(width: w, height: h)
            .clipShape(MouthShape())
            .overlay(MouthShape().stroke(Color(red: 0.4, green: 0.16, blue: 0.13), lineWidth: max(1, w * 0.05)))
        }
    }
}

private struct MouthShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        let left = CGPoint(x: rect.minX, y: rect.minY + h * 0.18)
        let right = CGPoint(x: rect.maxX, y: rect.minY + h * 0.18)
        path.move(to: left)
        // Top lip: a soft upward curve.
        path.addQuadCurve(to: right, control: CGPoint(x: rect.midX, y: rect.minY - h * 0.12))
        // Round bottom.
        path.addCurve(to: left,
                      control1: CGPoint(x: rect.maxX + w * 0.02, y: rect.maxY + h * 0.2),
                      control2: CGPoint(x: rect.minX - w * 0.02, y: rect.maxY + h * 0.2))
        path.closeSubpath()
        return path
    }
}

/// The file drops into the mouth and shrinks away.
private struct SwallowMotion: ViewModifier {
    let still: Bool
    let size: CGFloat
    @State private var gone = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(gone ? 0.1 : 1)
            .offset(x: gone ? 0 : size * 0.3, y: gone ? size * 0.17 : -size * 0.3)
            .opacity(gone ? 0 : 1)
            .onAppear {
                guard !still else { gone = true; return }
                withAnimation(.easeIn(duration: 0.32)) { gone = true }
            }
    }
}

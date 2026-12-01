//
//  FileDropMouth.swift
//  HeyMate
//
//  Shake the pointer while dragging a file and HeyMate pops up beside it
//  with its mouth open. Drop the file in, and it offers two things to do
//  with it: Chat (attach it to HeyMate's chat) or Share (the Mac share menu).
//  Dropping a file on the notch does the same. This replaces the notch shelf.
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
}

// MARK: - Controller

final class FileDropMouthController {
    static let enabledKey = "fileShakeToFeedHeyMate"
    nonisolated static let panelSize = CGSize(width: 232, height: 268)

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
    func swallow(_ urls: [URL], near point: CGPoint) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty, companionManager?.hasCompletedOnboarding == true else { return false }
        show(near: point)
        receive(files)
        return true
    }

    private func shakeDetected(at point: CGPoint) {
        guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true,
              companionManager?.hasCompletedOnboarding == true,
              !isShowing || model.phase == .swallowed else { return }
        show(near: point)
    }

    private func show(near point: CGPoint) {
        pendingClose?.cancel()
        model.phase = .waiting
        model.files = []
        model.notice = nil
        model.isTargeted = false
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(Self.frame(near: point), display: true)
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
        let files = Array(urls.filter(\.isFileURL).prefix(MateFileDrop.maximumItems))
        guard !files.isEmpty else { return false }
        pendingClose?.cancel()
        model.files = files
        model.isTargeted = false
        model.notice = urls.count > files.count ? "Took the first \(files.count) files." : nil
        model.phase = .swallowing
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard let self, model.phase == .swallowing else { return }
            model.phase = .swallowed
            panel?.makeKey()
        }
        return true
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

    /// Clicks in other apps close it once the file is in.
    private func clickedElsewhere() {
        guard isShowing, model.phase != .waiting else { return }
        close()
    }

    func close() {
        pendingClose?.cancel()
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        model.phase = .waiting
        model.files = []
        model.notice = nil
    }

    /// Beside the pointer, on the side with room, inside the visible screen.
    nonisolated static func frame(near point: CGPoint, visible: CGRect? = nil) -> CGRect {
        let screen = visible
            ?? NSScreen.screens.first { $0.frame.contains(point) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = panelSize
        var x = point.x + 28
        if x + size.width > screen.maxX - 8 { x = point.x - 28 - size.width }
        x = max(screen.minX + 8, min(x, screen.maxX - 8 - size.width))
        let y = max(screen.minY + 8, min(point.y - size.height / 2, screen.maxY - 8 - size.height))
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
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
    let onChat: () -> Void
    let onShare: () -> Void
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(NotchUsageStore.reduceMotionKey) private var reduceNotchMotion = false
    @State private var appeared = false

    private var still: Bool { reduceMotion || reduceNotchMotion }
    private var mouthOpen: Bool { model.phase == .waiting || model.phase == .swallowing }
    private var faceSize: CGFloat { model.phase == .swallowed ? 52 : 104 }

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                if model.phase == .swallowed {
                    Text("Got it. What now?")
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
                .frame(height: model.phase == .swallowed ? 56 : 120)

            if model.phase == .swallowed {
                fileChip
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
                    Text("HeyMate swallows it, then asks what to do.")
                        .font(DS.Fonts.caption)
                        .foregroundStyle(DS.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: FileDropMouthController.panelSize.width - 12,
               height: FileDropMouthController.panelSize.height - 12)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color(red: 0.08, green: 0.08, blue: 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(model.isTargeted ? DS.Colors.accent : Color.white.opacity(0.07),
                              lineWidth: model.isTargeted ? 1.5 : 1)
        )
        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
        .scaleEffect(appeared || still ? 1 : 0.86, anchor: .leading)
        .opacity(appeared || still ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in onDrop(urls) } isTargeted: { model.isTargeted = $0 }
        .animation(still ? nil : .spring(response: 0.32, dampingFraction: 0.78), value: model.phase)
        .animation(still ? nil : .easeOut(duration: 0.16), value: model.isTargeted)
        .environment(\.colorScheme, .dark)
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
            // The mouth: wide open while waiting, gulping as the file goes in.
            Ellipse()
                .fill(Color(red: 0.16, green: 0.06, blue: 0.06))
                .overlay(alignment: .bottom) {
                    Ellipse().fill(Color(red: 0.81, green: 0.29, blue: 0.47))
                        .frame(width: size * 0.16, height: size * 0.07)
                        .offset(y: -size * 0.02)
                        .opacity(mouthOpen ? 1 : 0)
                }
                .frame(width: size * (mouthOpen ? 0.34 : 0.16),
                       height: size * (model.isTargeted ? 0.3 : (mouthOpen ? 0.22 : 0.05)))
                .offset(y: size * 0.17)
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

    private var fileChip: some View {
        HStack(spacing: 10) {
            Image(systemName: model.files.count > 1 ? "doc.on.doc.fill" : "doc.fill")
                .font(.system(size: 18))
                .foregroundStyle(DS.Colors.textSecondary)
                .frame(width: 30, height: 36)
                .background(RoundedRectangle(cornerRadius: 6).fill(DS.Colors.surface3))
            VStack(alignment: .leading, spacing: 2) {
                Text(model.files.count > 1 ? "\(model.files.count) files" : (model.files.first?.lastPathComponent ?? ""))
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundStyle(DS.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(DS.Fonts.micro)
                    .foregroundStyle(DS.Colors.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DS.Colors.surface1))
    }

    private var detail: String {
        if model.files.count > 1 {
            return model.files.prefix(2).map(\.lastPathComponent).joined(separator: ", ")
        }
        guard let url = model.files.first,
              let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return "File" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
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

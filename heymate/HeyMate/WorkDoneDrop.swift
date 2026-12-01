//
//  WorkDoneDrop.swift
//  HeyMate
//
//  When a mate finishes background work you are not watching, the result
//  drops from the notch: the mate, "<work> is ready" with a done tag, the
//  first line of what it found, and two ways in. "Open doc" opens the file
//  the work made, when the reply names one, with a QuickLook preview beside
//  it; "Full report" opens the chat with the whole answer.
//

import AppKit
import QuickLookThumbnailing
import SwiftUI

nonisolated enum WorkDoneDocument {
    private static let kinds: Set<String> = ["md", "markdown", "pdf", "docx", "doc", "pages", "key", "pptx",
                                             "xlsx", "csv", "numbers", "html", "txt", "rtf", "png", "jpg", "jpeg"]

    /// The first existing local document a reply links or names.
    static func find(in reply: String, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL? {
        let pattern = #"(?:file://)?(/(?:Users|Volumes|private|tmp)/[^\s\)\]\"'`<>]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(reply.startIndex..., in: reply)
        for match in regex.matches(in: reply, range: range) {
            guard let pathRange = Range(match.range(at: 1), in: reply) else { continue }
            var path = String(reply[pathRange]).removingPercentEncoding ?? String(reply[pathRange])
            while let last = path.last, ".,;:".contains(last) { path.removeLast() }
            let ext = (path as NSString).pathExtension.lowercased()
            if kinds.contains(ext), fileExists(path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    /// The opening line of a reply, short enough for one row.
    static func summary(_ reply: String, limit: Int = 96) -> String {
        let firstLine = reply.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") } ?? ""
        let plain = firstLine.replacingOccurrences(of: "**", with: "")
        return plain.count > limit ? String(plain.prefix(limit - 1)) + "…" : plain
    }
}

@MainActor
final class WorkDonePresenter {
    private var panel: NSPanel?
    private var autoHide: Task<Void, Never>?
    private var isHovered = false
    private static let size = CGSize(width: 560, height: 150)
    private static let stays: Duration = .seconds(16)

    func present(title: String, mate: Mate?, reply: String, onOpenChat: @escaping () -> Void) {
        guard !QuietPolicy.shouldSilenceAnnouncements(), let screen = NSScreen.main else { return }
        let document = WorkDoneDocument.find(in: reply)
        let panel = panel ?? makePanel()
        self.panel = panel
        let view = WorkDoneView(
            title: title, summary: WorkDoneDocument.summary(reply), mate: mate, reply: reply, document: document,
            onOpenDocument: { [weak self] in
                self?.dismiss()
                if let document { NSWorkspace.shared.open(document) }
            },
            onFullReport: { [weak self] in
                self?.dismiss()
                onOpenChat()
            },
            onClose: { [weak self] in self?.dismiss() },
            onHover: { [weak self] inside in
                self?.isHovered = inside
                if !inside { self?.scheduleAutoHide() }
            })
        panel.contentView = NSHostingView(rootView: view.alwaysDarkSurface())
        let top = screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        panel.setFrame(CGRect(x: screen.frame.midX - Self.size.width / 2, y: top - Self.size.height - 6,
                              width: Self.size.width, height: Self.size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        UISoundPlayer.shared.play(.jobDone, volume: 0.4)
        scheduleAutoHide()
    }

    func dismiss() {
        autoHide?.cancel()
        autoHide = nil
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        } completionHandler: { [weak panel] in
            MainThread.run { panel?.orderOut(nil) }
        }
    }

    private func scheduleAutoHide() {
        autoHide?.cancel()
        autoHide = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.stays)
            guard let self, !Task.isCancelled, !self.isHovered else { return }
            self.dismiss()
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.title = "HeyMate Work Done"
        panel.appearance = NSAppearance(named: .darkAqua)
        return panel
    }
}

struct WorkDoneView: View {
    let title: String
    let summary: String
    let mate: Mate?
    let reply: String
    let document: URL?
    var onOpenDocument: () -> Void
    var onFullReport: () -> Void
    var onClose: () -> Void
    var onHover: (Bool) -> Void
    @State private var shown = false
    @State private var thumbnail: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if let mate { MateFaceView(mate: mate, size: 40) }
                else { Image(systemName: "checkmark.seal.fill").font(.system(size: 30)) }
            }
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(SetupLocalization.format("%@ is ready", title))
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(SetupLocalization.text("DONE"))
                        .font(.system(size: 9, weight: .heavy))
                        .tracking(1)
                        .foregroundStyle(Color(red: 0.55, green: 0.92, blue: 0.6))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(red: 0.55, green: 0.92, blue: 0.6), lineWidth: 1.2))
                }
                if !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    if document != nil {
                        Button(action: onOpenDocument) {
                            Label(SetupLocalization.text("Open doc"), systemImage: "doc.text")
                        }
                        .dsCapsuleButtonStyle(.primary)
                        .keyboardShortcut(.defaultAction)
                    }
                    Button(action: onFullReport) {
                        Label(SetupLocalization.text("Full report"), systemImage: "text.alignleft")
                    }
                    .dsCapsuleButtonStyle(document == nil ? .primary : .secondary)
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
            preview
                .rotationEffect(.degrees(shown && !reducesMotion ? 3 : 0))
                // Clear of the close button in the corner.
                .padding(.trailing, 22)
                .padding(.top, 6)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.black))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
        .overlay(alignment: .topTrailing) {
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.8))
            .padding(8)
            .accessibilityLabel(SetupLocalization.text("Close"))
            .keyboardShortcut(.cancelAction)
        }
        .scaleEffect(y: shown || reducesMotion ? 1 : 0.6, anchor: .top)
        .opacity(shown || reducesMotion ? 1 : 0)
        .onHover(perform: onHover)
        .onAppear {
            withAnimation(reducesMotion ? nil : .spring(response: 0.42, dampingFraction: 0.78)) { shown = true }
        }
        .task(id: document) { await loadThumbnail() }
        .accessibilityElement(children: .contain)
    }

    /// The file itself when there is one, else the answer on a small paper.
    @ViewBuilder private var preview: some View {
        if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 104, height: 112)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                .accessibilityHidden(true)
        } else {
            Text(reply)
                .font(.system(size: 5.5))
                .foregroundStyle(DS.Colors.paperInk)
                .lineLimit(18)
                .padding(7)
                .frame(width: 104, height: 112, alignment: .topLeading)
                .background(PaperSurface(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                .accessibilityHidden(true)
        }
    }

    private func loadThumbnail() async {
        guard let document else { thumbnail = nil; return }
        let request = QLThumbnailGenerator.Request(fileAt: document, size: CGSize(width: 208, height: 224),
                                                   scale: 2, representationTypes: .thumbnail)
        if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
            thumbnail = representation.nsImage
        }
    }
}

import AppKit
import Combine
import SwiftUI

@MainActor
final class NotchFileShelf: ObservableObject {
    @Published private(set) var entries: [URL] = []
    @Published private(set) var pending: [URL] = []
    @Published private(set) var lastDrop: UUID?
    @Published private(set) var feedback: String?
    @Published private(set) var attached: Set<URL> = []

    private let directory: URL
    private let files: FileManager
    private var animatedDrop: UUID?

    init(directory: URL = HeyMateDataDirectory.url.appendingPathComponent("Notch Shelf", isDirectory: true),
         files: FileManager = .default) {
        self.directory = directory
        self.files = files
        guard Self.isShelfDirectory(directory) else { return }
        entries = ((try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { Self.isRegularFile($0) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    @discardableResult
    func receive(_ urls: [URL]) -> Bool {
        let candidates = Array(Set(urls.filter(\.isFileURL))).sorted { $0.path < $1.path }
        guard !candidates.isEmpty else { return false }
        let remaining = max(0, MateFileDrop.maximumItems - entries.count)
        guard remaining > 0 else {
            feedback = "The shelf is full. Clear a file before adding another."
            return false
        }
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            feedback = "Couldn’t open the shelf."
            return false
        }
        guard Self.isShelfDirectory(directory) else {
            feedback = "Couldn’t open the shelf."
            return false
        }
        var copies: [URL] = []
        for url in candidates where copies.count < remaining {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard !entries.contains(url), Self.isRegularFile(url),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  Int64(size) <= MateChatDocuments.maximumBytes else { continue }
            let destination = MateFileDrop.uniqueURL(for: url.lastPathComponent, in: directory, fileManager: files)
            do {
                try files.copyItem(at: url, to: destination)
                copies.append(destination)
                attached.remove(destination)
            } catch { continue }
        }
        guard !copies.isEmpty else {
            feedback = "No files added. The shelf accepts local files up to 25 MB."
            return false
        }
        entries.insert(contentsOf: copies, at: 0)
        pending.insert(contentsOf: copies, at: 0)
        feedback = copies.count == candidates.count ? nil : "Added \(copies.count) of \(candidates.count) files."
        lastDrop = UUID()
        HeyMateAnalytics.track(.featureUsed(.fileShelved))
        return true
    }

    func keepPending() {
        pending = []
        feedback = "Kept on the shelf."
    }

    func consumeDropReaction() -> Bool {
        guard let lastDrop, lastDrop != animatedDrop else { return false }
        animatedDrop = lastDrop
        return true
    }

    static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? [])
            .compactMap { $0 as? URL }
    }

    func remove(_ url: URL) {
        guard Self.isShelfDirectory(directory), entries.contains(url) else { return }
        do {
            try files.removeItem(at: url)
            entries.removeAll { $0 == url }
            pending.removeAll { $0 == url }
            attached.remove(url)
        } catch {
            feedback = "Couldn’t clear the shelf copy."
        }
    }

    @discardableResult
    func attach(_ urls: [URL], using handOff: (URL) -> String?) -> Bool {
        guard Self.isShelfDirectory(directory) else { return false }
        var count = 0
        var error: String?
        for url in urls where entries.contains(url) && !attached.contains(url) && Self.isRegularFile(url) {
            if let problem = handOff(url) { error = problem; continue }
            count += 1
            attached.insert(url)
            remove(url)
        }
        if count > 0 {
            feedback = attached.isEmpty
                ? (error ?? "Added to the mate’s draft.")
                : "Added to the draft. A shelf copy couldn’t be cleared."
        } else if let error { feedback = error }
        return count > 0
    }

    nonisolated private static func isRegularFile(_ url: URL) -> Bool {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    nonisolated private static func isShelfDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}

struct NotchFileShelfView: View {
    @ObservedObject var shelf: NotchFileShelf
    let mate: Mate?
    var isVisible = true
    let attach: ([URL]) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(NotchUsageStore.reduceMotionKey) private var reduceNotchMotion = false
    @State private var isTargeted = false
    @State private var isExpanded = false
    @State private var mouthOpen = false
    @State private var movingFile = false
    @State private var showsFile = false
    @State private var reaction: Task<Void, Never>?

    private var reducesDropMotion: Bool { reduceMotion || reduceNotchMotion }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                if let mate { blob(for: mate) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("File shelf").font(DS.Fonts.control)
                    Text(isTargeted ? "Drop to keep here" : "Drop files here")
                        .font(DS.Fonts.caption)
                        .foregroundStyle(DS.Colors.textSecondary)
                }
                Spacer(minLength: 4)
                Button(action: chooseFiles) {
                    Image(systemName: "plus").font(DS.Glyph.small).dsIconHitArea()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Choose files for shelf")
                .help("Choose files for shelf")
            }
            if !shelf.pending.isEmpty {
                Text(shelf.pending.map(\.lastPathComponent).joined(separator: ", "))
                    .font(DS.Fonts.caption).lineLimit(2)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { pendingActions }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 5) { pendingActions }
                }
            }
            if !shelf.entries.isEmpty {
                DisclosureGroup("On shelf · \(shelf.entries.count)", isExpanded: $isExpanded) {
                    ForEach(shelf.entries, id: \.self) { url in
                        HStack(spacing: 6) {
                            Text(url.lastPathComponent).lineLimit(1).help(url.lastPathComponent)
                            Spacer(minLength: 0)
                            if let mate, !shelf.attached.contains(url) {
                                Button("Attach") { attach([url]) }
                                    .accessibilityLabel("Attach \(url.lastPathComponent) to \(mate.name)")
                            }
                            Button {
                                shelf.remove(url)
                            } label: { Image(systemName: "xmark") }
                                .accessibilityLabel("Remove \(url.lastPathComponent) from shelf")
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 3)
                    }
                }
                .disclosureGroupStyle(.ds)
                .font(DS.Fonts.caption)
            }
            if let feedback = shelf.feedback {
                Text(feedback).font(DS.Fonts.caption).foregroundStyle(DS.Colors.textSecondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsSurface(.card)
        .overlay {
            RoundedRectangle(cornerRadius: DS.CornerRadius.medium)
                .strokeBorder(isTargeted ? DS.Colors.focusRing : .clear)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in shelf.receive(urls) } isTargeted: { isTargeted = $0 }
        .onChange(of: isVisible, initial: true) { _, shown in
            if shown {
                animateDrop()
            } else {
                stopDropReaction()
            }
        }
        .onChange(of: shelf.lastDrop) { _, _ in animateDrop() }
        .onChange(of: reducesDropMotion) { _, enabled in
            if enabled { stopDropReaction() }
        }
        .onDisappear { stopDropReaction() }
    }

    @ViewBuilder private var pendingActions: some View {
        Button("Keep on shelf") { shelf.keepPending() }.dsCapsuleButtonStyle(.secondary)
        if let mate {
            Button("Attach to \(mate.name)") { attach(shelf.pending) }.dsCapsuleButtonStyle(.primary)
        }
    }

    private func blob(for mate: Mate) -> some View {
        BlobatarLiveView(mate: mate, token: "BlobatarTide", size: 40,
                         expression: mouthOpen || isTargeted ? .attention : .still)
            .overlay {
                if mouthOpen || isTargeted {
                    Ellipse().fill(.black.opacity(0.75)).frame(width: 11, height: 9).offset(y: 6)
                }
                if showsFile {
                    Image(systemName: "doc.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .scaleEffect(movingFile ? 0.15 : 1)
                        .offset(x: movingFile ? 0 : 20, y: movingFile ? 6 : -10)
                        .opacity(movingFile ? 0 : 1)
                }
            }
            .accessibilityHidden(true)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add to shelf"
        panel.begin { response in
            if response == .OK { shelf.receive(panel.urls) }
        }
    }

    private func animateDrop() {
        guard isVisible, mate != nil, shelf.consumeDropReaction() else { return }
        stopDropReaction()
        guard !reducesDropMotion else { return }
        mouthOpen = true
        movingFile = false
        showsFile = true
        reaction = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(120))
                withAnimation(.easeIn(duration: 0.22)) { movingFile = true }
                try await Task.sleep(for: .milliseconds(240))
                withAnimation(.easeOut(duration: 0.12)) { mouthOpen = false; showsFile = false }
            } catch { return }
        }
    }

    private func stopDropReaction() {
        reaction?.cancel()
        reaction = nil
        mouthOpen = false
        movingFile = false
        showsFile = false
    }
}

import AppKit
import ApplicationServices

/// Finds installed apps by a loosely spoken name ("Claude Duet", "claude
/// duet", "ClaudeDuet", a misheard "Cloud Duet") so mates and drives can
/// open apps that aren't in the short built-in list.
enum InstalledApplications {
    static let searchFolders: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
    ]

    /// Every .app one level inside the usual folders, by display name.
    static func all() -> [(name: String, url: URL)] {
        var found: [(String, URL)] = []
        var seen = Set<String>()
        for folder in searchFolders {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in items where url.pathExtension == "app" {
                let name = url.deletingPathExtension().lastPathComponent
                if seen.insert(name.lowercased()).inserted { found.append((name, url)) }
            }
        }
        return found
    }

    /// Lowercased letters and digits only, so spacing and punctuation don't matter.
    static func key(_ name: String) -> String {
        String(name.lowercased().replacingOccurrences(of: ".app", with: "").filter { $0.isLetter || $0.isNumber })
    }

    /// The best match among `candidates`: exact, then one name containing
    /// the other, then a close spelling (speech often swaps a letter or two).
    static func bestMatch(for spoken: String, in candidates: [String]) -> String? {
        let wanted = key(spoken)
        guard !wanted.isEmpty else { return nil }
        if let exact = candidates.first(where: { key($0) == wanted }) { return exact }
        let containing = candidates.filter { name in
            let have = key(name)
            return have.count >= 3 && (have.contains(wanted) || wanted.contains(have))
        }
        if let shortest = containing.min(by: { abs(key($0).count - wanted.count) < abs(key($1).count - wanted.count) }) {
            return shortest
        }
        let allowed = max(1, wanted.count / 3)
        let scored = candidates.map { ($0, editDistance(key($0), wanted)) }.filter { $0.1 <= allowed }
        return scored.min { $0.1 < $1.1 }?.0
    }

    static func url(named spoken: String) -> URL? {
        let apps = all()
        guard let name = bestMatch(for: spoken, in: apps.map(\.name)) else { return nil }
        return apps.first { $0.name == name }?.url
    }

    /// Up to `limit` installed app names closest to `spoken`, for an error
    /// that helps the model try again.
    static func suggestions(for spoken: String, limit: Int = 3) -> [String] {
        let wanted = key(spoken)
        return all().map(\.name)
            .sorted { editDistance(key($0), wanted) < editDistance(key($1), wanted) }
            .prefix(limit).map { $0 }
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}

/// Native window control: opens apps and lays their front windows out on
/// the screen through Accessibility, without a drive or any clicking.
@MainActor
enum MacWindowArranger {
    enum Layout: String {
        case sideBySide = "side_by_side"
        case fill
        case left
        case right
    }

    /// Frames (Accessibility coordinates: top-left origin) for `count`
    /// windows in `visible` (also top-left origin).
    nonisolated static func frames(count: Int, layout: Layout, in visible: CGRect) -> [CGRect] {
        guard count > 0 else { return [] }
        switch layout {
        case .fill:
            return Array(repeating: visible, count: count)
        case .left:
            return Array(repeating: CGRect(x: visible.minX, y: visible.minY, width: visible.width / 2, height: visible.height), count: count)
        case .right:
            return Array(repeating: CGRect(x: visible.midX, y: visible.minY, width: visible.width / 2, height: visible.height), count: count)
        case .sideBySide:
            let width = (visible.width / CGFloat(count)).rounded(.down)
            return (0..<count).map { index in
                CGRect(x: visible.minX + CGFloat(index) * width, y: visible.minY, width: width, height: visible.height)
            }
        }
    }

    /// The main screen's usable area (below the menu bar, beside the Dock)
    /// in Accessibility coordinates.
    static func visibleFrame() -> CGRect {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let screen, let primary = NSScreen.screens.first else { return .zero }
        let frame = screen.visibleFrame
        return CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Opens (if needed) and arranges the named apps. Returns a line for the model.
    static func arrange(appNames: [String], layout: Layout) async -> (text: String, isError: Bool) {
        guard AXIsProcessTrusted() else {
            return ("HeyMate needs Accessibility permission to move windows. Ask the person to allow it in System Settings › Privacy & Security › Accessibility.", true)
        }
        var apps: [(name: String, app: NSRunningApplication)] = []
        var problems: [String] = []
        for name in appNames {
            if let app = await launch(name) {
                apps.append((app.localizedName ?? name, app))
            } else {
                let hints = InstalledApplications.suggestions(for: name)
                problems.append("couldn't find an app called \(name)" + (hints.isEmpty ? "" : " (closest installed: \(hints.joined(separator: ", ")))"))
            }
        }
        guard !apps.isEmpty else { return (problems.joined(separator: "; ") + ".", true) }

        let targets = frames(count: apps.count, layout: layout, in: visibleFrame())
        var placed: [String] = []
        for ((name, app), frame) in zip(apps, targets) {
            guard let window = await frontWindow(of: app) else {
                problems.append("\(name) has no window to move")
                continue
            }
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            set(window, position: frame.origin, size: frame.size)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            placed.append(name)
        }
        if let last = apps.last?.app {
            NSApp.yieldActivation(to: last)
            for (_, app) in apps { app.activate(options: []) }
        }
        var text = placed.isEmpty ? "Nothing was moved." : "Arranged \(placed.joined(separator: " and ")) \(layout == .sideBySide && placed.count > 1 ? "side by side" : layout.rawValue.replacingOccurrences(of: "_", with: " "))."
        if !problems.isEmpty { text += " Also: " + problems.joined(separator: "; ") + "." }
        return (text, placed.isEmpty)
    }

    /// Running app by name, or launched from its installed copy.
    static func launch(_ name: String) async -> NSRunningApplication? {
        if let running = DriveTakeOverController.runningApplication(named: name) { return running }
        guard let url = InstalledApplications.url(named: name) else { return nil }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        return try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// The app's main (or first) window, waiting up to ~5 s for a just-opened
    /// app; an app that is running with no window is asked to reopen one.
    static func frontWindow(of app: NSRunningApplication) async -> AXUIElement? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var askedToReopen = false
        for attempt in 0..<20 {
            if let window = copyWindow(element) { return window }
            if !askedToReopen, attempt >= 2 {
                askedToReopen = true
                await reopen(app)
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// Sends the app the same "reopen" a Dock click does, so an app with no
    /// window (Finder showing only the desktop) opens one.
    static func reopen(_ app: NSRunningApplication) async {
        guard let url = app.bundleURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    private static func copyWindow(_ application: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(application, kAXMainWindowAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return (value as! AXUIElement)
        }
        if AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
           let windows = value as? [AXUIElement] {
            return windows.first
        }
        return nil
    }

    private static func set(_ window: AXUIElement, position: CGPoint, size: CGSize) {
        var position = position, size = size
        // Size, then position, then size again: some apps clamp size to the
        // screen the window is still on before it moves.
        if let sizeValue = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        }
        if let positionValue = AXValueCreate(.cgPoint, &position) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue)
        }
        if let sizeValue = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        }
    }
}

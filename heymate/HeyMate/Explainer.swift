//
//  Explainer.swift
//  HeyMate
//
//  A drawn explanation: the reply carries one ```js program of step(n),
//  say("…") and drawing calls (paper, sticky, write, arrow, …). The drawing
//  engine (mate-draw-engine.js with mate-draw-pieces.js prepended) runs
//  it in a transparent web view over the screen, and each say() line's
//  strokes are drawn while HeyMate speaks that line.
//

import AppKit
import WebKit
import ApplicationServices

nonisolated enum ExplainerParser {
    // The closing fence is optional: models sometimes end the block with a broken fence (two backticks and noise) or none.
    private static let blockPattern = #"```(?:js|javascript)[ \t]*\n([\s\S]*?)(?:```|\n`{1,2}[^\n]*\s*$|$)"#
    private static let sayPattern = #"say\(\s*(["'`])((?:\\.|(?!\1)[\s\S])*)\1\s*\)"#

    /// The reply without its program, the program, and its say() lines in order.
    static func extract(from text: String) -> (text: String, program: String?, lines: [String]) {
        if let compiled = ExplanationProgram.compile(text), let opening = text.range(of: ExplanationProgram.fence) {
            let tail = text[opening.upperBound...]
            let end = tail.range(of: "```")?.upperBound ?? text.endIndex
            var rest = text
            rest.removeSubrange(opening.lowerBound..<end)
            if let error = compiled.error { rest += "\n" + error }
            return (rest, compiled.lines.isEmpty ? nil : compiled.source, compiled.lines)
        }
        guard let regex = try? NSRegularExpression(pattern: blockPattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let blockRange = Range(match.range, in: text),
              let codeRange = Range(match.range(at: 1), in: text) else {
            return (text, nil, [])
        }
        let program = String(text[codeRange])
        let lines = sayLines(in: program)
        // A code block that never speaks is code they asked for, not a drawing.
        guard !lines.isEmpty else { return (text, nil, []) }
        var rest = text
        rest.removeSubrange(blockRange)
        return (rest, program, lines)
    }

    /// The program so far in a reply still streaming in, and whether its block has closed.
    static func streamingProgram(in text: String) -> (code: String, closed: Bool)? {
        if let compiled = ExplanationProgram.compile(text) { return (compiled.source, compiled.closed) }
        guard let open = text.range(of: "```js\n") ?? text.range(of: "```javascript\n") else { return nil }
        let rest = text[open.upperBound...]
        if let close = rest.range(of: "```") { return (String(rest[..<close.lowerBound]), true) }
        // A last line that is only a broken fence is not code.
        if let fence = rest.range(of: #"\n`{1,2}[^\n]*$"#, options: .regularExpression) { return (String(rest[..<fence.lowerBound]), false) }
        return (String(rest), false)
    }

    /// Where a program block still arriving starts, so it is never shown.
    static func openBlockStart(in text: String) -> String.Index? {
        if let opening = text.range(of: ExplanationProgram.fence) {
            return text[opening.upperBound...].contains("```") ? nil : opening.lowerBound
        }
        guard let start = text.range(of: "```js") ?? text.range(of: "```javascript") else { return nil }
        return text[start.upperBound...].contains("```") ? nil : start.lowerBound
    }

    static func sayLines(in program: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: sayPattern) else { return [] }
        return regex.matches(in: program, range: NSRange(program.startIndex..., in: program)).compactMap { match in
            guard let range = Range(match.range(at: 2), in: program) else { return nil }
            let line = String(program[range])
                .replacingOccurrences(of: #"\\(["'`\\])"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: "\\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return line.isEmpty ? nil : line
        }
    }

    /// A program that only points (step, say, target, hover, point): the reply showed where things are, drew nothing.
    static func onlyPoints(_ program: String) -> Bool {
        let withoutSaid = program.replacingOccurrences(of: sayPattern, with: "", options: .regularExpression)
        guard let calls = try? NSRegularExpression(pattern: #"\b([A-Za-z_$][\w$]*)\s*\("#) else { return false }
        let names = calls.matches(in: withoutSaid, range: NSRange(withoutSaid.startIndex..., in: withoutSaid)).compactMap {
            Range($0.range(at: 1), in: withoutSaid).map { String(withoutSaid[$0]) }
        }
        let pointers: Set<String> = ["target", "hover", "point"]
        return names.contains(where: pointers.contains) && names.allSatisfy { pointers.contains($0) || $0 == "step" }
    }

    /// Legacy programs remain available to trusted local diagnostics. Talk
    /// accepts validated command data, including when a model ignores its prompt.
    static func validatedTalkReply(_ text: String, availableIDs: [String: String] = [:]) -> String {
        if let compiled = ExplanationProgram.compile(text, availableIDs: availableIDs) {
            guard let error = compiled.error, let opening = text.range(of: ExplanationProgram.fence) else { return text }
            let end = text[opening.upperBound...].range(of: "```")?.upperBound ?? text.endIndex
            let replacement = compiled.rows.isEmpty ? error : ExplanationProgram.fence + compiled.rows.joined(separator: "\n") + "\n```\n" + error
            return String(text[..<opening.lowerBound]) + replacement + String(text[end...])
        }
        let legacy = extract(from: text)
        guard legacy.program != nil else { return text }
        return legacy.text + "\nI couldn't show that drawing. Please ask me to draw it again."
    }
}

/// The overlay the program draws on. Click-through except over its cards and
/// 3D figures, which can be dragged, closed, made full screen, turned and
/// clicked; it stays until the next explanation, a clear, or a while after the
/// last line is spoken and nobody has touched it.
@MainActor
final class ExplainerWindowController: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private var panel: NSPanel?
    private var webView: WKWebView?
    private var metalOverlay: DaVinciMetalOverlay?
    private var clearButton: NSButton?
    private var controlsPanel: NSPanel?
    private var inspectionPanel: NSPanel?
    private var inspectionPicker: NSPopUpButton?
    private var inspectionTask: Task<Void, Never>?
    private var askAboutInspectedPart: ((String) -> Void)?
    private var followUpPanel: NSPanel?
    private var followUpPreferenceObserver: NSObjectProtocol?
    private var followUps: (messageID: UUID, actions: [ReplyFollowUps.Suggestion],
                            select: (ReplyFollowUps.Suggestion) -> Void, dismiss: () -> Void, present: () -> Void)?
    private var interactionPanels: [NSPanel] = []
    /// Where the cards and figures are, in the overlay's top-left points: the mouse reaches the page only there.
    private var hitRects: [CGRect] = []
    private var mouseTimer: Timer?
    private var keepFor: TimeInterval?
    /// A clicked part of a 3D figure, by name.
    var onAskAboutPart: ((String) -> Void)?
    /// A line points at something on the screen: where (AppKit global points), its name, and the screen.
    var onPoint: ((CGPoint, String?, CGRect) -> Void)?
    var onDropPointing: (() -> Void)?
    var onReplayInterrupted: (() -> Void)?
    private(set) var isReplayingChatDrawing = false
    /// A drawn button was pressed: its kind (open, copy, ask, handoff) and value.
    var onButton: ((String, Any?) -> Void)?
    /// A line's action is heard: its role (type, copy, open, handoff), text, and where on screen (AppKit global
    /// points, as HeyMate's computer use takes them).
    var onAction: ((String, String, CGPoint?, (() -> Bool)?, (() -> Bool)?) -> Void)?
    private var canvasSize: CGSize = .zero
    private let sounds = DrawingSoundPlayer()
    private var isLoaded = false
    private var pendingScripts: [String] = []
    private var closeTask: Task<Void, Never>?
    private var heldTurn: ObjectIdentifier?

    func holdForTurn(_ owner: ObjectIdentifier) {
        guard isShowing else { return }
        heldTurn = owner
        closeTask?.cancel()
        closeTask = nil
        panel?.orderFrontRegardless()
    }

    func releaseTurnHold(_ owner: ObjectIdentifier) {
        guard heldTurn == owner else { return }
        heldTurn = nil
        if isShowing { closeLater(after: keepFor ?? 60) }
    }
    private var screenChangeObservers: [NSObjectProtocol] = []
    private var screenInputMonitor: Any?
    private var screenChangeTask: Task<Void, Never>?
    private var sourceWindowObserver: AXObserver?
    /// The source window's frame when watching began. Some apps post moved or
    /// resized for no real change; those must not clear the annotations.
    private var sourceWindowElement: AXUIElement?
    private var sourceApplicationElement: AXUIElement?
    private var sourceWindowAXFrame: CGRect?
    private var screenMarkSource: String?
    private var screenMarkIDs: Set<Int> = []
    private var screenMarkAnchors: [Int: ScreenAnnotationAnchor] = [:]
    private var screenCapture: ScreenSnapshot?
    private var sourcePage: ScreenAnnotationAnchor.Capture?
    private var captureNeedsRebase = false
    private enum ScreenDragPhase {
        case idle, waiting(CGPoint), dragging(CGPoint)
    }
    private var screenDragPhase: ScreenDragPhase = .idle
    private var scrollRefreshTask: Task<Void, Never>?
    private var latestScroll: (point: CGPoint?, time: ContinuousClock.Instant)?
    /// Display frames when the drawing opened.
    private var screenLayout: [CGRect] = []

    private static func currentScreenLayout() -> [CGRect] { NSScreen.screens.map(\.frame) }

    private static func axFrame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?, sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func sourceWindowMovedOrResized() {
        guard let window = sourceWindowElement, let now = Self.axFrame(of: window) else {
            screenChanged(reason: "source window moved or resized")
            return
        }
        guard let before = sourceWindowAXFrame else { sourceWindowAXFrame = now; return }
        // Sub-point jitter from live resize bookkeeping is not a move.
        guard abs(now.minX - before.minX) > 1 || abs(now.minY - before.minY) > 1
                || abs(now.width - before.width) > 1 || abs(now.height - before.height) > 1 else { return }
        sourceWindowAXFrame = now
        screenChanged(reason: "source window moved or resized")
    }
    private var captureContext: [String: Any] = [:]
    private var sourceWindowNumber: CGWindowID?
    private var sourceWindowBounds: CGRect?
    private var lastWindowCheck = Date.distantPast

    func bindCapture(_ capture: ScreenSnapshot?) {
        stopTrackingScreenMarks()
        screenCapture = capture
        sourcePage = capture.flatMap { ScreenCapture.annotationCapture(for: $0, allowCompletedDrag: true) }
        captureContext = capture.map {
            ["id": $0.captureID.uuidString, "displayID": $0.displayID.map { NSNumber(value: $0) } ?? NSNull(),
             "frame": [$0.displayFrame.minX, $0.displayFrame.minY, $0.displayFrame.width, $0.displayFrame.height],
             "pixelWidth": $0.screenshotWidthInPixels, "pixelHeight": $0.screenshotHeightInPixels]
        } ?? [:]
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let source = windows.first { window in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  window[kCGWindowOwnerPID as String] as? Int32 != ProcessInfo.processInfo.processIdentifier,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return frame.width > 100 && frame.height > 100
        }
        sourceWindowNumber = capture?.sourceWindowID ?? (source?[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        sourceWindowBounds = capture?.sourceWindowFrame ?? (source?[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        if let number = sourceWindowNumber { captureContext["windowID"] = number }
        let capturedWindow = windows.first { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == sourceWindowNumber }
        captureContext["windowOwner"] = capturedWindow?[kCGWindowOwnerName as String] as? String ?? ""
        watchSourceWindow()
        if let capture, let frame = panel?.frame {
            run(Self.projectedScreenshotScript(capture, canvas: canvasSize, overlayFrame: frame))
        }
        if let capture {
            // A PDF page can keep moving after the last observed wheel event.
            let needsRebase = !ScreenCapture.isCurrent(capture) || sourcePage?.pdfPageMoved() == true
            if sourcePage?.matchesPage() == false || (needsRebase && annotationEvidence(allowCompletedDrag: true) == nil) {
                screenChanged(reason: "source changed after capture", immediately: true)
                return
            }
            let source = capture.captureID.uuidString
            screenMarkSource = source
            captureNeedsRebase = needsRebase
            run("HeyMateCanvas.bindScreenMarks(\(Self.jsString(source)), \(captureNeedsRebase))")
        }
    }

    private func watchSourceWindow() {
        if let observer = sourceWindowObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        sourceWindowObserver = nil
        sourceWindowElement = nil
        sourceApplicationElement = nil
        sourceWindowAXFrame = nil
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.075)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return }
        var observer: AXObserver?
        let result = AXObserverCreate(app.processIdentifier, { _, _, _, context in
            guard let context else { return }
            let owner = Unmanaged<ExplainerWindowController>.fromOpaque(context).takeUnretainedValue()
            MainThread.run { owner.sourceWindowMovedOrResized() }
        }, &observer)
        guard result == .success, let observer else { return }
        let window = unsafeBitCast(focused, to: AXUIElement.self)
        sourceWindowElement = window
        sourceApplicationElement = element
        sourceWindowAXFrame = Self.axFrame(of: window)
        for notification in [kAXMovedNotification, kAXResizedNotification] {
            AXObserverAddNotification(observer, window, notification as CFString, Unmanaged.passUnretained(self).toOpaque())
        }
        sourceWindowObserver = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    private func watchScreenChanges() {
        screenLayout = Self.currentScreenLayout()
        screenChangeObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // This also fires when the Dock or menu bar shifts the visible
                // area. Only a real display change makes the drawing wrong.
                guard let self, Self.currentScreenLayout() != self.screenLayout else { return }
                self.dismiss()
            }
        })
        guard !isReplayingChatDrawing else { return }
        screenChangeObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let identifier = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard identifier != Bundle.main.bundleIdentifier else { return }
            Task { @MainActor [weak self] in self?.screenChanged(reason: "application activated: \(identifier ?? "unknown")") }
        })
        screenChangeObservers.append(NotificationCenter.default.addObserver(
            forName: BrowserBridge.pageChanged, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in self?.screenChanged(reason: "browser page changed") } })
        screenChangeObservers.append(NotificationCenter.default.addObserver(
            forName: BrowserBridge.pageScrolled, object: nil, queue: .main
        ) { [weak self] notification in
            let address = notification.object as? String
            Task { @MainActor [weak self] in self?.browserScrolled(address: address) }
        })
        screenChangeObservers.append(NotificationCenter.default.addObserver(
            forName: ScreenCapture.pageScrollKeyPressed, object: nil, queue: .main
        ) { [weak self] _ in
            MainThread.run {
                guard let self, self.screenMarkSource != nil else { return }
                self.screenScrolled(at: nil)
            }
        })
        screenInputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let point = event.cgEvent?.location
            let type = event.type
            Task { @MainActor [weak self] in
                switch type {
                case .scrollWheel: if let point { self?.screenScrolled(at: point) }
                case .leftMouseDown: self?.screenMouseDown(at: point)
                case .leftMouseDragged: self?.screenDragged()
                case .leftMouseUp: self?.screenMouseUp()
                default: break
                }
            }
        }
    }

    private func stopTrackingScreenMarks() {
        scrollRefreshTask?.cancel()
        scrollRefreshTask = nil
        latestScroll = nil
        screenMarkSource = nil
        screenMarkIDs.removeAll()
        screenMarkAnchors.removeAll()
        screenCapture = nil
        sourcePage = nil
        captureNeedsRebase = false
        screenDragPhase = .idle
    }

    private func annotationEvidence(allowCompletedDrag: Bool = false) -> ScreenAnnotationAnchor.Capture? {
        guard let screenCapture, let evidence = ScreenCapture.annotationCapture(for: screenCapture, allowCompletedDrag: allowCompletedDrag),
              evidence.matchesFocusedWindow(pid: NSWorkspace.shared.frontmostApplication?.processIdentifier) else { return nil }
        return evidence
    }

    private func validatedScreenPoint(_ point: CGPoint) -> CGPoint? {
        guard let panel, point.x.isFinite, point.y.isFinite, panel.frame.contains(point),
              captureContext["stale"] as? Bool != true, latestScroll == nil else { return nil }
        guard let screenCapture else { return captureContext.isEmpty ? point : nil }
        guard sourcePage?.matchesPage() != false else { return nil }
        if !captureNeedsRebase, ScreenCapture.isCurrent(screenCapture) { return point }
        guard let translated = annotationEvidence()?.resolveAppKitPoint(point) else { return nil }
        return panel.frame.contains(translated) ? translated : nil
    }

    private func browserScrolled(address: String?) {
        guard screenMarkSource != nil, BrowserBridge.isBridgeBrowserFrontmost else { return }
        if let address, !address.isEmpty, let original = sourcePage?.webDocument?.address {
            guard sourcePage?.matchesPage() == true else {
                screenChanged(reason: "source page changed", immediately: true)
                return
            }
            guard original == address else { return }
            screenScrolled(at: nil)
        } else {
            screenChanged(reason: "browser scroll could not be matched to the captured page", immediately: true)
        }
    }

    private func screenScrolled(at point: CGPoint?) {
        if let point, let frame = sourceWindowBounds ?? sourceWindowAXFrame, !frame.contains(point),
           screenMarkAnchors.count == screenMarkIDs.count { return }
        guard screenMarkSource != nil, screenChangeTask == nil,
              !screenMarkIDs.isEmpty || annotationEvidence(allowCompletedDrag: true) != nil else {
            screenChanged(reason: "screen scrolled", immediately: true)
            return
        }
        onDropPointing?()
        if !captureNeedsRebase {
            captureNeedsRebase = true
            run("HeyMateCanvas.screenScrolling()")
        }
        latestScroll = (point, .now)
        guard scrollRefreshTask == nil else { return }
        scrollRefreshTask = Task { [weak self] in
            var firstRefresh = true
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(42))
                guard let self, !Task.isCancelled, let scroll = self.latestScroll else { return }
                self.updateScreenMarks(at: scroll.point, validateSource: firstRefresh)
                firstRefresh = false
                guard !Task.isCancelled else { return }
                if scroll.time.duration(to: .now) >= .milliseconds(140) {
                    self.latestScroll = nil
                    self.updateScreenMarks(at: nil)
                    self.scrollRefreshTask = nil
                    return
                }
            }
        }
    }

    private func screenMouseDown(at point: CGPoint?) {
        guard let point, screenMarkSource != nil, screenChangeTask == nil,
              (sourceWindowBounds ?? sourceWindowAXFrame)?.contains(point) == true,
              screenMarkAnchors.values.contains(where: { $0.viewportFrames()?.contains(where: { $0.contains(point) }) == true }) else {
            screenChanged(reason: "screen clicked")
            return
        }
        // A press in the scroll viewport may start a pan after a pause.
        // Keep existing marks while the gesture resolves and block stale pointers.
        captureContext["stale"] = true
        captureContext["staleReason"] = "screen clicked"
        screenDragPhase = .waiting(point)
    }

    private func screenDragged() {
        switch screenDragPhase {
        case .idle: return
        case .waiting(let origin), .dragging(let origin):
            screenDragPhase = .dragging(origin)
            screenScrolled(at: origin)
        }
    }

    private func screenMouseUp() {
        let phase = screenDragPhase
        screenDragPhase = .idle
        switch phase {
        case .idle: return
        case .waiting: screenChanged(reason: "screen clicked")
        case .dragging(let origin): screenScrolled(at: origin)
        }
    }

    private func updateScreenMarks(at point: CGPoint?, validateSource: Bool = true) {
        guard let source = screenMarkSource, let panel, panel.frame.width > 0, panel.frame.height > 0 else { return }
        // The app or browser may change documents without sending a bridge
        // event. Verify at the start and end of the scroll burst, then use
        // only the tracked element and viewport on intermediate frames.
        if validateSource, sourcePage?.matchesFocusedWindow(pid: NSWorkspace.shared.frontmostApplication?.processIdentifier) == false {
            screenChanged(reason: "source page changed", immediately: true)
            return
        }
        let xScale = canvasSize.width / panel.frame.width
        let yScale = canvasSize.height / panel.frame.height
        var updates: [[String: Any]] = []
        for id in Array(screenMarkIDs) {
            guard var anchor = screenMarkAnchors[id] else {
                updates.append(["id": id, "drop": true])
                screenMarkIDs.remove(id)
                screenMarkAnchors.removeValue(forKey: id)
                continue
            }
            let frames = anchor.viewportFrames() ?? []
            if let point, !frames.isEmpty, !frames.contains(where: { $0.contains(point) }) { continue }
            let offset: CGPoint
            let opacity: Double
            switch anchor.position(in: ScreenAnnotationAnchor.clippedViewport(frames), allowsPartialVisibility: true) {
            case let .visible(position, coverage):
                offset = position
                opacity = coverage
            case .hidden:
                offset = anchor.appliedOffset
                opacity = 0
            case .invalid where latestScroll != nil:
                // Some accessibility trees report partially clipped geometry during scrolling.
                offset = anchor.appliedOffset
                opacity = 0
            case .invalid:
                updates.append(["id": id, "drop": true])
                screenMarkIDs.remove(id)
                screenMarkAnchors.removeValue(forKey: id)
                continue
            }
            let dx = offset.x - anchor.appliedOffset.x
            let dy = offset.y - anchor.appliedOffset.y
            guard abs(dx) >= 0.5 || abs(dy) >= 0.5 || opacity != anchor.appliedOpacity else { continue }
            updates.append(["id": id, "dx": dx * xScale, "dy": dy * yScale, "opacity": opacity])
            anchor.appliedOffset = offset
            anchor.appliedOpacity = opacity
            screenMarkAnchors[id] = anchor
        }
        sendScreenMarkUpdates(updates, source: source)
    }

    private func sendScreenMarkUpdates(_ updates: [[String: Any]], source: String) {
        if !updates.isEmpty, let data = try? JSONSerialization.data(withJSONObject: updates),
           let json = String(data: data, encoding: .utf8) {
            run("HeyMateCanvas.scrollScreenMarks(\(Self.jsString(source)), \(json))")
        }
    }

    private func screenChanged(reason: String = "screen changed", immediately: Bool = false) {
        screenDragPhase = .idle
        let wasStale = captureContext["stale"] as? Bool == true
        captureContext["stale"] = true
        captureContext["staleReason"] = reason
        if immediately {
            // Drop on the first wheel event. Waiting for a quiet period leaves
            // a marker pinned over the wrong content throughout momentum scroll.
            if !wasStale || screenChangeTask != nil || screenMarkSource != nil {
                screenChangeTask?.cancel()
                screenChangeTask = nil
                dropScreenPointing()
            }
            return
        }
        screenChangeTask?.cancel()
        screenChangeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.screenChangeTask = nil
            self.dropScreenPointing()
        }
    }

    private func dropScreenPointing() {
        stopTrackingScreenMarks()
        onDropPointing?()
        run("HeyMateCanvas.screenChanged()")
    }

    var isShowing: Bool { panel != nil }
    var activeFrame: CGRect? { panel?.frame }
    var activeCanvasSize: CGSize? { isShowing ? canvasSize : nil }

    // A drawing that arrives while the reply streams in: the response it
    // belongs to, the program fed so far, its say() lines so far, whether it is complete, and the voice telling it.
    private(set) var streamOwner: ObjectIdentifier?
    private(set) var dismissedStreamOwner: ObjectIdentifier?
    func resetStreamDismissal() { dismissedStreamOwner = nil }
    private var fedProgram = ""
    var streamLines: [String] = []
    var streamDone = false
    var streamSpeaker: Task<Void, Never>?

    /// Do not spend a spoken beat while WebKit is still loading. The JS barrier
    /// also waits behind queued begin/feed commands before synthesis starts.
    func waitUntilReady() async throws {
        let deadline = Date().addingTimeInterval(15)
        while !isLoaded {
            try Task.checkCancellation()
            guard isShowing, Date() < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(40))
        }
        guard let webView else { throw CancellationError() }
        _ = try await webView.evaluateJavaScript("Boolean(window.HeyMateCanvas)")
        try Task.checkCancellation()
    }

    /// Starts a drawing for a reply still streaming in; feed() adds to it. A drawing already showing is
    /// continued instead: it stays, and the new turn draws on.
    func beginStream(owner: ObjectIdentifier, on screenFrame: CGRect, canvas: CGSize? = nil, screenshot: Data? = nil) {
        if isShowing, panel?.frame == screenFrame,
           Self.canReuseCanvas(current: canvasSize, requested: canvas, frame: screenFrame) {
            continueDrawing(screenshot: screenshot)
        } else {
            show(program: nil, on: screenFrame, canvas: canvas, screenshot: screenshot)
        }
        streamOwner = owner
    }

    /// Shows a whole program at once: on the drawing already there when there is one.
    func showOrContinue(program: String, on screenFrame: CGRect, canvas: CGSize? = nil, screenshot: Data? = nil) {
        if isShowing, panel?.frame == screenFrame,
           Self.canReuseCanvas(current: canvasSize, requested: canvas, frame: screenFrame) {
            continueDrawing(screenshot: screenshot)
            feed(program, done: true)
        } else {
            show(program: program, on: screenFrame, canvas: canvas, screenshot: screenshot)
        }
    }

    /// Replaying marks made against another image size shifts their targets.
    /// Restart the canvas rather than interpreting fresh pixels in stale units.
    static func canReuseCanvas(current: CGSize, requested: CGSize?, frame: CGRect) -> Bool {
        let next = requested.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? frame.size
        return current == next
    }

    private func continueDrawing(screenshot: Data?) {
        clearFollowUps()
        streamSpeaker?.cancel()
        streamSpeaker = nil
        closeTask?.cancel()
        closeTask = nil
        keepFor = nil
        fedProgram = ""
        streamLines = []
        streamDone = false
        lineStarts = [:]
        beatTimings = []
        run(Self.screenshotScript(screenshot, canvas: canvasSize))
        run("HeyMateCanvas.continue()")
        if screenshot == nil { run("HeyMateCanvas.screenChanged()") }
    }

    /// What the drawing on screen holds now, in the canvas's words for the model, or nil when nothing is drawn.
    func drawingState() async -> String? {
        guard let webView, isLoaded else { return nil }
        let state = try? await webView.evaluateJavaScript("HeyMateCanvas.state()") as? String
        guard let state, !state.isEmpty else { return nil }
        let live = try? await webView.evaluateJavaScript("""
        JSON.stringify(HeyMateCanvas.inspectFigures().map(figure => ({
          id: figure.id, yaw: figure.yaw, zoom: figure.zoom, motions: figure.motions,
          parts: figure.parts.slice(0,64).map(part => ({
            id: part.id, name: part.name, color: part.color, visible: part.visible, position: part.position
          })),
          moreParts: Math.max(0,figure.parts.length-64)
        })))
        """) as? String
        let ids = commandInventory.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }.joined(separator: ", ")
        // The live state shows the model each figure's and part's own id (a copied wheel is
        // "st1p71"); a follow-up that moves one by that id must not be refused as unknown.
        let everyID = try? await webView.evaluateJavaScript(
            "JSON.stringify(HeyMateCanvas.inspectFigures().map(f => ({id: f.id, parts: f.parts.map(p => ({id: p.id}))})))") as? String
        for (id, kind) in Self.liveIDs(fromInspection: everyID) where commandInventory[id] == nil { commandInventory[id] = kind }
        let presented = metalOverlay?.diagnostics ?? [:]
        return state + (validationError.map { "\nIncomplete drawing: " + $0 } ?? "") + "\nNative presentation receipt: \(presented)" + (ids.isEmpty ? "" : "\nNamed command ids for follow-up edits: " + ids) +
            (live == nil || live == "[]" ? "" : "\nLive 3D state: " + (live ?? ""))
    }

    /// Figure and part ids in an `inspectFigures` reading.
    nonisolated static func liveIDs(fromInspection json: String?) -> [String: String] {
        guard let data = json?.data(using: .utf8),
              let figures = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [:] }
        var ids: [String: String] = [:]
        for figure in figures {
            if let id = figure["id"] as? String { ids[id] = "figure" }
            for part in figure["parts"] as? [[String: Any]] ?? [] {
                if let id = part["id"] as? String { ids[id] = "part" }
            }
        }
        return ids
    }

    func rendererState() async -> [String: Any] {
        let drawing = await drawingState()
        let figures = try? await webView?.evaluateJavaScript("HeyMateCanvas.inspectFigures()")
        let drawing2D = try? await webView?.evaluateJavaScript("HeyMateCanvas.inspectDrawing()")
        let inputHits = interactionPanels.map { input in
            ["expected": input.windowNumber,
             "actual": NSWindow.windowNumber(at: CGPoint(x: input.frame.midX, y: input.frame.midY), belowWindowWithWindowNumber: 0)]
        }
        let background = panel.map { CGPoint(x: $0.frame.minX + 8, y: $0.frame.minY + 8) } ?? .zero
        return ["showing": isShowing, "streamDone": streamDone, "lines": streamLines.count,
                "drawing": drawing ?? "", "native": metalOverlay?.diagnostics ?? [:], "beats": beatTimings,
                "figures": figures ?? [],
                "drawing2D": drawing2D ?? [:], "commandRows": commandRows,
                "validationError": validationError ?? "",
                "captureWidth": canvasSize.width, "captureHeight": canvasSize.height,
                "frontmostApp": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
                "capture": captureContext,
                "backgroundClickThrough": panel?.ignoresMouseEvents ?? true,
                "inputWindows": interactionPanels.map { [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] },
                "inputHitTests": inputHits, "drawingWindow": panel?.windowNumber ?? 0,
                "backgroundHitWindow": NSWindow.windowNumber(at: background, belowWindowWithWindowNumber: 0),
                "interactiveRects": hitRects.map { [$0.minX, $0.minY, $0.width, $0.height] }]
    }

    /// The whole program so far; the canvas runs its complete statements and waits for the rest.
    func feed(_ program: String, done: Bool) {
        guard program != fedProgram || done else { return }
        fedProgram = program
        run("HeyMateCanvas.feed(\(Self.jsString(program)), \(done))")
    }

    /// `canvas` is the screenshot the model saw, in pixels: its coordinates are the drawing's.
    func show(program: String?, on screenFrame: CGRect, canvas: CGSize? = nil, screenshot: Data? = nil, replay: Bool = false) {
        close()
        // The drawing canvas (mate-draw-native.js over the engine and pieces, handed over as text);
        // mate-host.js paints 2D. Three.js supplies scene math, mate-three-parts.js builds the
        // meshes, and native Metal paints the 3D stages.
        let scripts = ["three-r159.min", "mate-three", "mate-three-parts", "mate-metal-bridge", "mate-stage3d", "mate-host"].map(Self.resource)
        guard let native = Self.resource("mate-draw-native"), let engine = Self.resource("mate-draw-engine"),
              let pieces = Self.resource("mate-draw-pieces"), !scripts.contains(nil) else { return }
        isReplayingChatDrawing = replay

        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(WKUserScript(source: "globalThis.__heymateNativeMetal = true; globalThis.__heymateMetalSession = \(Self.jsString(UUID().uuidString));",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.add(WeakMessageHandler(self), name: "heymate")
        configuration.userContentController.addUserScript(WKUserScript(
            source: "window.__mateSources = {native: \(Self.jsString(native)), engine: \(Self.jsString(engine)), pieces: \(Self.jsString(pieces))};",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        for case let script? in scripts {
            configuration.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let webView = ExplainerWebView(frame: CGRect(origin: .zero, size: screenFrame.size), configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = self

        let panel = NSPanel(contentRect: screenFrame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = replay ? .windowBackgroundColor : .clear
        panel.hasShadow = replay
        panel.level = .floating
        panel.ignoresMouseEvents = !replay
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let content = NSView(frame: CGRect(origin: .zero, size: screenFrame.size))
        content.wantsLayer = true
        webView.autoresizingMask = [.width, .height]
        content.addSubview(webView)
        let clearTitle = replay ? "Close Replay" : "Clear drawings"
        let clearButton = NSButton(title: replay ? clearTitle : "Clear", target: self, action: #selector(clearDrawing))
        clearButton.wantsLayer = true
        clearButton.image = NSImage(systemSymbolName: replay ? "xmark" : "eraser", accessibilityDescription: nil)
        clearButton.imagePosition = .imageLeading
        clearButton.bezelStyle = .rounded
        clearButton.font = .systemFont(ofSize: 13, weight: .medium)
        clearButton.toolTip = clearTitle
        clearButton.setAccessibilityLabel(clearTitle)
        clearButton.setAccessibilityIdentifier("drawing-clear")
        let clearWidth: CGFloat = replay ? 110 : 88
        clearButton.frame = CGRect(x: 0, y: 0, width: clearWidth, height: 32)
        let controlsX = replay ? screenFrame.maxX - clearWidth : screenFrame.midX - clearWidth / 2
        let controlsY = screenFrame.maxY - (replay ? 32 : 78)
        let controls = NSPanel(contentRect: CGRect(x: controlsX, y: controlsY, width: clearWidth, height: 32),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        controls.isOpaque = false
        controls.backgroundColor = .clear
        controls.hasShadow = true
        controls.level = .floating
        controls.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        controls.contentView = clearButton
        self.controlsPanel = controls
        self.clearButton = clearButton
        panel.contentView = content
        panel.setFrame(screenFrame, display: false)
        panel.orderFrontRegardless()
        panel.addChildWindow(controls, ordered: .above)
        controls.orderFrontRegardless()

        self.panel = panel
        self.webView = webView
        watchScreenChanges()
        hitRects = []
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainThread.run { self?.followMouse() }
        }
        isLoaded = false
        lineStarts = [:]
        beatTimings = []
        let canvasSize = canvas.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? screenFrame.size
        self.canvasSize = canvasSize
        pendingScripts = [Self.screenshotScript(screenshot, canvas: canvasSize),
                          Self.startScript(canvas: canvasSize, widthInPoints: screenFrame.width)]
        if let program { feed(program, done: true) }
        webView.loadHTMLString(Self.page, baseURL: nil)
    }

    private var lineStarts: [Int: Date] = [:]
    var commandInventory: [String: String] = [:]
    var commandRows: [String] = []
    var validationError: String?
    private var beatTimings: [[String: Any]] = []

    /// HeyMate starts speaking say() line k (0-based): its strokes draw now (mateCanvas.line).
    func lineStart(_ k: Int) {
        lineStarts[k] = Date()
        beatTimings.append(["line": k, "playbackAt": Date().timeIntervalSince1970 * 1000,
                            "initialMeshes": metalOverlay?.diagnostics["meshes"] ?? 0])
        if beatTimings.count > 12 { beatTimings.removeFirst() }
        HeyMateLog.log("Explainer beat \(k) playback started", category: "ExplainerTiming")
        run("HeyMateCanvas.line(\(k))")
    }
    /// Line k has been heard: how long it took (mateCanvas.lineLength).
    func lineEnd(_ k: Int) {
        guard let start = lineStarts[k] else { return }
        if let index = beatTimings.lastIndex(where: { $0["line"] as? Int == k }) {
            beatTimings[index]["endedAt"] = Date().timeIntervalSince1970 * 1000
        }
        run("HeyMateCanvas.lineLength(\(k), \(max(0.2, Date().timeIntervalSince(start))))")
    }

    /// Every line has been spoken: the canvas lets the rest go, then the drawing stays up a while.
    func finish(keepingFor seconds: TimeInterval = 60) {
        run("HeyMateCanvas.finish()")
        keepFor = seconds
        showFollowUpsIfReady()
        closeLater(after: seconds)
    }

    func inspectSavedScene(onAsk: @escaping (String) -> Void) {
        guard isReplayingChatDrawing else { return }
        askAboutInspectedPart = onAsk
        clearButton?.title = "Close"
        clearButton?.setAccessibilityLabel("Close inspection")
        // A finished stream releases buttons but still expects every visual beat.
        // Advance those beats without narration to build the static scene.
        run("""
        MateStage3D.inspect();
        for (let k = 0; k < \(streamLines.count); k++) {
            HeyMateCanvas.line(k);
            HeyMateCanvas.lineLength(k, 0.01);
        }
        HeyMateCanvas.finish();
        """)
        inspectionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await waitUntilReady()
                // Finished beats can still arrive over several animation frames.
                for _ in 0..<24 {
                    try await Task.sleep(for: .milliseconds(80))
                    guard let webView, !Task.isCancelled else { return }
                    let names = try await webView.evaluateJavaScript("MateStage3D.inspectionParts()") as? [String] ?? []
                    try Task.checkCancellation()
                    if !names.isEmpty { showInspectionParts(names) }
                }
            } catch { return }
        }
    }

    private func showInspectionParts(_ names: [String]) {
        guard let panel, let controlsPanel else { return }
        let names = Array(names.filter { !$0.isEmpty && $0.count <= 120 }.prefix(80))
        guard !names.isEmpty, names != inspectionPicker?.itemTitles else { return }
        let picker = inspectionPicker ?? NSPopUpButton(frame: .zero, pullsDown: false)
        let previous = picker.titleOfSelectedItem
        picker.removeAllItems()
        picker.addItems(withTitles: names)
        if let previous, names.contains(previous) { picker.selectItem(withTitle: previous) }
        if inspectionPanel != nil { return }

        picker.setAccessibilityLabel("Named parts")
        let ask = NSButton(title: "Ask about part", target: self, action: #selector(askSelectedPart))
        ask.bezelStyle = .rounded
        let width: CGFloat = 306
        let origin = CGPoint(x: max(panel.frame.minX, controlsPanel.frame.maxX - width), y: controlsPanel.frame.minY - 34)
        let bar = KeyableNotchPanel(contentRect: CGRect(origin: origin, size: CGSize(width: width, height: 32)),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let content = NSView(frame: CGRect(x: 0, y: 0, width: width, height: 32))
        picker.frame = CGRect(x: 4, y: 3, width: 174, height: 26)
        ask.frame = CGRect(x: 184, y: 3, width: 118, height: 26)
        content.addSubview(picker)
        content.addSubview(ask)
        picker.nextKeyView = ask
        ask.nextKeyView = picker
        bar.initialFirstResponder = picker
        bar.backgroundColor = .windowBackgroundColor
        bar.level = .floating
        bar.contentView = content
        inspectionPicker = picker
        inspectionPanel = bar
        panel.addChildWindow(bar, ordered: .above)
        bar.makeKeyAndOrderFront(nil)
    }

    @objc private func askSelectedPart() {
        guard let part = inspectionPicker?.titleOfSelectedItem else { return }
        askAboutInspectedPart?(part)
    }

    func stageFollowUps(_ actions: [ReplyFollowUps.Suggestion], messageID: UUID, owner: ObjectIdentifier,
                        onSelect: @escaping (ReplyFollowUps.Suggestion) -> Void, onDismiss: @escaping () -> Void,
                        onPresent: @escaping () -> Void) {
        guard !isReplayingChatDrawing, streamOwner == owner, !actions.isEmpty, panel != nil else { return }
        clearFollowUps()
        followUps = (messageID, Array(actions.prefix(2)), onSelect, onDismiss, onPresent)
        followUpPreferenceObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                if ReplyFollowUps.isEnabled { self?.showFollowUpsIfReady() }
                else { self?.hideFollowUpPanel() }
            }
        }
        showFollowUpsIfReady()
    }

    func clearFollowUps(for messageID: UUID? = nil) {
        if let messageID, followUps?.messageID != messageID { return }
        if let followUpPreferenceObserver {
            NotificationCenter.default.removeObserver(followUpPreferenceObserver)
            self.followUpPreferenceObserver = nil
        }
        hideFollowUpPanel()
        followUps = nil
    }

    func focusFollowUps() {
        guard ReplyFollowUps.isEnabled, let followUpPanel, followUpPanel.isVisible else {
            NSSound.beep()
            return
        }
        followUpPanel.makeKeyAndOrderFront(nil)
        followUpPanel.makeFirstResponder(followUpPanel.initialFirstResponder)
    }

    private func hideFollowUpPanel() {
        if let followUpPanel {
            panel?.removeChildWindow(followUpPanel)
            followUpPanel.orderOut(nil)
            self.followUpPanel = nil
        }
    }

    private func showFollowUpsIfReady() {
        guard ReplyFollowUps.isEnabled, keepFor != nil, followUpPanel == nil,
              let followUps, let panel, let controlsPanel else { return }

        let dismissButton = NSButton(title: "", target: self, action: #selector(dismissFollowUpButtons))
        dismissButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss follow-ups")
        dismissButton.bezelStyle = .rounded
        dismissButton.toolTip = "Dismiss suggestions for this reply"
        dismissButton.setAccessibilityLabel("Dismiss follow-ups")
        let buttons = followUps.actions.enumerated().map { index, suggestion in
            let button = NSButton(title: suggestion.label, target: self, action: #selector(selectFollowUpButton(_:)))
            button.tag = index
            button.bezelStyle = .rounded
            button.toolTip = suggestion.request
            button.setAccessibilityIdentifier("drawing-follow-up-\(index)")
            button.setAccessibilityLabel(suggestion.label)
            button.setAccessibilityHelp(suggestion.kind == .task ? "Review this task before starting it" : suggestion.request)
            (button.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail
            return button
        }
        let controls = NSStackView(views: buttons + [dismissButton])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 4
        controls.edgeInsets = NSEdgeInsets(top: 4, left: 5, bottom: 4, right: 5)
        for button in buttons { button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let size = controls.fittingSize
        let width = min(size.width, max(32, panel.frame.width - 16))
        let frame = CGRect(x: panel.frame.midX - width / 2, y: controlsPanel.frame.minY - size.height - 3,
                           width: width, height: size.height)
        let actions = KeyableNotchPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        actions.title = "Drawing Follow-Ups"
        actions.isOpaque = false
        actions.backgroundColor = .clear
        actions.hasShadow = true
        actions.level = panel.level
        actions.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let keyboardControls = buttons + [dismissButton]
        for (index, button) in keyboardControls.enumerated() {
            button.nextKeyView = keyboardControls[(index + 1) % keyboardControls.count]
        }
        actions.contentView = controls
        actions.initialFirstResponder = buttons.first
        followUpPanel = actions
        panel.addChildWindow(actions, ordered: .above)
        actions.orderFrontRegardless()
        followUps.present()
    }

    @objc private func selectFollowUpButton(_ sender: NSButton) {
        guard ReplyFollowUps.isEnabled, let followUps, followUps.actions.indices.contains(sender.tag) else { return }
        followUps.select(followUps.actions[sender.tag])
    }

    @objc private func dismissFollowUpButtons() { followUps?.dismiss() }

    private func closeLater(after seconds: TimeInterval) {
        closeTask?.cancel()
        guard heldTurn == nil else { return }
        closeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    func close() {
        clearFollowUps()
        inspectionTask?.cancel()
        inspectionTask = nil
        askAboutInspectedPart = nil
        inspectionPicker = nil
        if let inspectionPanel {
            panel?.removeChildWindow(inspectionPanel)
            inspectionPanel.orderOut(nil)
            self.inspectionPanel = nil
        }
        if isReplayingChatDrawing, streamSpeaker != nil { onReplayInterrupted?() }
        onReplayInterrupted = nil
        isReplayingChatDrawing = false
        stopTrackingScreenMarks()
        heldTurn = nil
        for interaction in interactionPanels {
            panel?.removeChildWindow(interaction)
            interaction.orderOut(nil)
        }
        interactionPanels = []
        if let observer = sourceWindowObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        sourceWindowObserver = nil
        sourceWindowElement = nil
        sourceApplicationElement = nil
        sourceWindowAXFrame = nil
        sourceWindowNumber = nil
        sourceWindowBounds = nil
        captureContext = [:]
        screenChangeTask?.cancel(); screenChangeTask = nil
        for observer in screenChangeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        screenChangeObservers = []
        if let screenInputMonitor { NSEvent.removeMonitor(screenInputMonitor) }
        screenInputMonitor = nil
        closeTask?.cancel()
        closeTask = nil
        sounds.stopAll()
        mouseTimer?.invalidate()
        mouseTimer = nil
        hitRects = []
        keepFor = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "heymate")
        streamSpeaker?.cancel()
        streamSpeaker = nil
        streamOwner = nil
        fedProgram = ""
        streamLines = []
        streamDone = false
        commandInventory = [:]
        commandRows = []
        validationError = nil
        metalOverlay?.removeFromSuperview()
        metalOverlay = nil
        controlsPanel?.orderOut(nil)
        if let controlsPanel { panel?.removeChildWindow(controlsPanel) }
        controlsPanel = nil
        clearButton = nil
        webView?.navigationDelegate = nil
        webView = nil
        panel?.orderOut(nil)
        panel = nil
        pendingScripts = []
        isLoaded = false
    }

    /// Only source-context checks need polling. Input belongs to bounded child
    /// panels, so the full-screen drawing never intercepts a background click.
    private func followMouse() {
        guard let panel else { return }
        if Date().timeIntervalSince(lastWindowCheck) > 0.3, let number = sourceWindowNumber {
            lastWindowCheck = Date()
            let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]] ?? []
            let current = (windows.first?[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
            if current != sourceWindowBounds || windows.first?[kCGWindowIsOnscreen as String] as? Bool == false {
                sourceWindowBounds = current
                screenChanged(reason: "source window bounds or visibility changed")
            } else if sourcePage?.matchesPage() == false {
                screenChanged(reason: "source page changed", immediately: true)
            }
        }
        panel.ignoresMouseEvents = !isReplayingChatDrawing
    }

    private func updateInteractionPanels() {
        guard let panel else { return }
        let surface = CGRect(origin: .zero, size: panel.frame.size)
        let rects = hitRects.prefix(32).map { $0.intersection(surface) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        while interactionPanels.count > rects.count {
            let removed = interactionPanels.removeLast()
            panel.removeChildWindow(removed)
            removed.orderOut(nil)
        }
        for (index, rect) in rects.enumerated() {
            let interaction: NSPanel
            if index < interactionPanels.count { interaction = interactionPanels[index] }
            else {
                interaction = ExplainerInputPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                interaction.isOpaque = false
                // Nonzero alpha keeps this bounded input surface in WindowServer
                // hit-testing while the drawing window itself stays click-through.
                interaction.backgroundColor = NSColor.black.withAlphaComponent(0.01)
                interaction.hasShadow = false
                interaction.level = panel.level
                interaction.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
                let input = ExplainerInputView()
                input.onInput = { [weak self] phase, event in
                    guard let self, let frame = self.panel?.frame else { return }
                    let global = event.window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
                    let delta = phase == "wheel" ? event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 16) : 0
                    self.run("HeyMateCanvas.input(\(Self.jsString(phase)), \(global.x - frame.minX), \(frame.maxY - global.y), \(-delta))")
                }
                interaction.contentView = input
                interactionPanels.append(interaction)
                panel.addChildWindow(interaction, ordered: .above)
            }
            let frame = CGRect(x: panel.frame.minX + rect.minX, y: panel.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
            interaction.setFrame(frame, display: false)
            interaction.orderFrontRegardless()
        }
        controlsPanel?.orderFrontRegardless()
        followUpPanel?.orderFrontRegardless()
    }

    func dismiss() {
        dismissedStreamOwner = heldTurn ?? streamOwner
        onDropPointing?()
        close()
    }

    @objc private func clearDrawing() { dismiss() }

    nonisolated func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let payload = body["body"]
        Task { @MainActor [weak self] in
            guard let self, message.webView === self.webView else { return }
            self.received(type, payload)
        }
    }

    private func ensureMetalOverlay() throws -> DaVinciMetalOverlay {
        if let metalOverlay { return metalOverlay }
        guard let content = panel?.contentView else {
            throw NativeMetalError.invalid("Missing Explainer content view")
        }
        guard let url = Bundle.main.url(forResource: "DaVinciShaders", withExtension: "txt") else {
            throw NativeMetalError.invalid("Missing DaVinci shader resource")
        }
        let overlay = try DaVinciMetalOverlay(frame: content.bounds, source: String(contentsOf: url, encoding: .utf8))
        overlay.onPresented = { [weak self] id, error in
            if let self, error == nil, let index = self.beatTimings.indices.last,
               self.beatTimings[index]["nativeAt"] == nil,
               let meshes = self.metalOverlay?.diagnostics["meshes"] as? Int,
               meshes > (self.beatTimings[index]["initialMeshes"] as? Int ?? 0) {
                self.beatTimings[index]["nativeAt"] = Date().timeIntervalSince1970 * 1000
            }
            self?.run("MateMetal.presented(\(Self.jsString(id)), \(error.map(Self.jsString) ?? "null"))")
        }
        content.addSubview(overlay)
        metalOverlay = overlay
        return overlay
    }

    private func received(_ type: String, _ payload: Any?) {
        switch type {
        case "beatVisible":
            guard let data = payload as? [String: Any], let line = data["line"] as? Int,
                  let index = beatTimings.lastIndex(where: { $0["line"] as? Int == line }),
                  beatTimings[index]["visualAt"] == nil else { return }
            let at = Date().timeIntervalSince1970 * 1000
            beatTimings[index]["visualAt"] = at
            let start = beatTimings[index]["playbackAt"] as? Double ?? at
            HeyMateLog.log("Explainer beat \(line) visible \(Int(at - start))ms after playback start", category: "ExplainerTiming")
        case "metal3d":
            guard let fields = payload as? [String: Any], let id = fields["id"] as? String else { return }
            guard fields["op"] as? String == "frame" else {
                metalOverlay?.receive(fields)
                return
            }
            do {
                try ensureMetalOverlay().receive(fields)
            } catch {
                let detail = error.localizedDescription
                NSLog("[Explainer] native Metal initialization failed: %@", detail)
                run("MateMetal.presented(\(Self.jsString(id)), \(Self.jsString(detail)), true)")
            }
        case "hitRects":
            hitRects = (payload as? [[Double]] ?? []).compactMap { r in
                guard r.count == 4, r.allSatisfy({ $0.isFinite && abs($0) <= 1_000_000 }) else { return nil }
                return CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
            }
            updateInteractionPanels()
        case "screenMarks":
            guard let fields = payload as? [String: Any],
                  let source = fields["source"] as? String, source == screenMarkSource,
                  let rows = fields["marks"] as? [[String: Any]], let frame = panel?.frame,
                  let primary = NSScreen.screens.first, canvasSize.width > 0, canvasSize.height > 0 else { break }
            guard sourcePage?.matchesPage() != false else {
                screenChanged(reason: "source page changed", immediately: true)
                break
            }
            let xScale = frame.width / canvasSize.width
            let yScale = frame.height / canvasSize.height
            let previousIDs = screenMarkIDs
            let visibleIDs = Set(rows.compactMap { Self.screenMarkID($0["id"]) })
            screenMarkIDs = visibleIDs
            screenMarkAnchors = screenMarkAnchors.filter { visibleIDs.contains($0.key) }
            let evidence = captureNeedsRebase || sourcePage?.hasPDFPages == true ? annotationEvidence(allowCompletedDrag: true) : nil
            var validatedMarks: [[String: Any]] = []
            for row in rows.prefix(32) {
                guard let id = Self.screenMarkID(row["id"]), !previousIDs.contains(id),
                      let box = row["box"] as? [Double], box.count == 4, box.allSatisfy(\.isFinite),
                      let anchor = row["anchor"] as? [Double], anchor.count == 2, anchor.allSatisfy(\.isFinite),
                      let application = sourceApplicationElement, let window = sourceWindowElement else { continue }
                let bounds = CGRect(x: frame.minX + box[0] * xScale,
                                    y: primary.frame.maxY - frame.maxY + box[1] * yScale,
                                    width: box[2] * xScale, height: box[3] * yScale)
                let point = CGPoint(x: frame.minX + anchor[0] * xScale, y: primary.frame.maxY - frame.maxY + anchor[1] * yScale)
                let pageAnchor = evidence?.pdfPageAnchor(at: point, markBounds: bounds)
                if captureNeedsRebase {
                    screenMarkAnchors[id] = pageAnchor ?? evidence?.anchor(at: point, markBounds: bounds)
                    // The renderer keeps new marks hidden until this update.
                    screenMarkAnchors[id]?.appliedOpacity = 0
                } else if let anchor = pageAnchor ?? ScreenAnnotationAnchor.find(in: application, window: window, at: point, markBounds: bounds) {
                    screenMarkAnchors[id] = anchor
                    // Keep already attached marks visible when later additions are hidden for validation.
                    validatedMarks.append(["id": id, "opacity": anchor.appliedOpacity])
                }
            }
            sendScreenMarkUpdates(validatedMarks, source: source)
            if captureNeedsRebase, latestScroll == nil { updateScreenMarks(at: nil) }
        case "pointAt":
            guard !isReplayingChatDrawing else { break }
            guard let fields = payload as? [String: Any], let frame = panel?.frame,
                  let x = fields["x"] as? Double, let y = fields["y"] as? Double, canvasSize.width > 0 else { break }
            let point = CGPoint(x: frame.minX + x * frame.width / canvasSize.width,
                                y: frame.maxY - y * frame.height / canvasSize.height)
            let role = fields["role"] as? String
            if let target = role == "build" ? point : validatedScreenPoint(point) {
                onPoint?(target, fields["label"] as? String, frame)
            }
        case "button":
            guard !isReplayingChatDrawing else { break }
            guard let fields = payload as? [String: Any], let kind = fields["kind"] as? String else { break }
            onButton?(kind, fields["value"])
        case "action":
            guard !isReplayingChatDrawing else { break }
            guard let fields = payload as? [String: Any], let role = fields["role"] as? String else { break }
            var point: CGPoint?
            if let x = fields["x"] as? Double, let y = fields["y"] as? Double, let frame = panel?.frame, canvasSize.width > 0 {
                point = CGPoint(x: frame.minX + x * frame.width / canvasSize.width,
                                y: frame.maxY - y * frame.height / canvasSize.height)
            }
            let original = point
            let resolved = role == "type" ? original.flatMap { validatedScreenPoint($0) } : original
            var editable: ScreenAnnotationAnchor.EditableTarget?
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if role == "type", let resolved, let pid, let primary = NSScreen.screens.first {
                editable = .at(CGPoint(x: resolved.x, y: primary.frame.maxY - resolved.y), pid: pid)
            }
            let validate: (() -> Bool)? = if role == "type", let original, let resolved, editable != nil {
                { [weak self] in
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
                    guard let current = self?.validatedScreenPoint(original) else { return false }
                    return hypot(current.x - resolved.x, current.y - resolved.y) <= 1
                }
            } else { nil }
            let focused: (() -> Bool)? = editable.map { target in
                { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && target.hasFocus() }
            }
            onAction?(role, fields["text"] as? String ?? "", role == "type" && editable == nil ? nil : resolved,
                      validate, focused)
        case "sound":
            if askAboutInspectedPart == nil, let description = payload as? [String: Any] { sounds.play(description) }
        case "findPhoto":
            guard !isReplayingChatDrawing else { break }
            guard let query = payload as? String else { break }
            Task { [weak self] in
                let url = await ExplainerPhotoFinder.find(query)
                HeyMateLog.log("🖼️ Photo \(query.prefix(120)) → \(url?.host ?? "none")", category: "Explainer")
                self?.run("HeyMateCanvas.photoFound(\(Self.jsString(query)), \(url.map { Self.jsString($0.absoluteString) } ?? "null"))")
            }
        case "askPart":
            guard let part = payload as? String else { break }
            if askAboutInspectedPart != nil, inspectionPicker?.itemTitles.contains(part) == true {
                inspectionPicker?.selectItem(withTitle: part)
            } else if !isReplayingChatDrawing {
                onAskAboutPart?(part)
            }
        case "touched":
            // Someone is using it: it stays as long again as it would have after its last line.
            if let keepFor { closeLater(after: keepFor) }
        case "empty":
            close()
        default:
            break
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            guard let self, webView === self.webView else { return }
            self.isLoaded = true
            let scripts = self.pendingScripts
            self.pendingScripts = []
            scripts.forEach(self.run)
        }
    }

    private func run(_ script: String) {
        guard let webView else { return }
        guard isLoaded else { pendingScripts.append(script); return }
        webView.evaluateJavaScript(script) { _, error in
            if let error { NSLog("[Explainer] script failed: \(error)") }
        }
    }

    private static func resource(_ name: String) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "js") else {
            NSLog("[Explainer] missing \(name).js in the app bundle")
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// A screen mark's id from the drawing engine. The engine names marks
    /// "s12"; an older engine sent the bare number. Reading only numbers
    /// left every mark unanchored, so a scroll wiped the drawing instead
    /// of carrying it along with the page.
    nonisolated static func screenMarkID(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        guard let text = value as? String else { return nil }
        return Int(text.hasPrefix("s") ? String(text.dropFirst()) : text)
    }

    private static func jsString(_ value: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [value])) ?? Data("[\"\"]".utf8)
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }

    /// Transport adapter only. Pixel statistics/selection run in the directly
    /// ported native algorithms in mate-host.js. Use the same captured image
    /// the model saw; never take an extra capture or reuse an earlier turn's.
    static func screenshotScript(_ data: Data?, canvas: CGSize) -> String {
        guard let data, let image = NSBitmapImageRep(data: data)?.cgImage,
              image.width == Int(canvas.width), image.height == Int(canvas.height),
              image.width > 0, image.height > 0, image.width * image.height <= 16_777_216 else {
            return "HeyMateCanvas.screenSampling.clear()"
        }
        let width = image.width, height = image.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return "HeyMateCanvas.screenSampling.clear()" }
        return "HeyMateCanvas.screenSampling.set({width: \(width), height: \(height), rgba: \(jsString(Data(rgba).base64EncodedString()))})"
    }

    static func projectedScreenshotScript(_ capture: ScreenSnapshot, canvas: CGSize, overlayFrame: CGRect) -> String {
        let width = Int(canvas.width), height = Int(canvas.height)
        guard width > 0, height > 0, width * height <= 16_777_216,
              let image = NSBitmapImageRep(data: capture.imageData)?.cgImage else {
            return "HeyMateCanvas.screenSampling.clear()"
        }
        let sourceWidth = image.width, sourceHeight = image.height
        guard sourceWidth > 0, sourceHeight > 0, sourceWidth * sourceHeight <= 16_777_216 else { return "HeyMateCanvas.screenSampling.clear()" }
        var source = [UInt8](repeating: 0, count: sourceWidth * sourceHeight * 4)
        let decoded = source.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: sourceWidth, height: sourceHeight,
                bitsPerComponent: 8, bytesPerRow: sourceWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: sourceWidth, height: sourceHeight))
            return true
        }
        guard decoded else { return "HeyMateCanvas.screenSampling.clear()" }
        let viewport = ExplanationProgram.viewport(captureFrame: capture.displayFrame,
            imageSize: CGSize(width: sourceWidth, height: sourceHeight), displayFrame: overlayFrame,
            existingFrame: overlayFrame, existingCanvas: canvas)
        let projection = viewport.projection
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let sourceY = Int(floor((Double(y) - projection.offsetY) / projection.scaleY))
            guard (0..<sourceHeight).contains(sourceY) else { continue }
            for x in 0..<width {
                let sourceX = Int(floor((Double(x) - projection.offsetX) / projection.scaleX))
                guard (0..<sourceWidth).contains(sourceX) else { continue }
                let from = (sourceY * sourceWidth + sourceX) * 4, to = (y * width + x) * 4
                rgba[to] = source[from]; rgba[to + 1] = source[from + 1]
                rgba[to + 2] = source[from + 2]; rgba[to + 3] = source[from + 3]
            }
        }
        return "HeyMateCanvas.screenSampling.set({width: \(width), height: \(height), rgba: \(jsString(Data(rgba).base64EncodedString()))})"
    }

    /// mateCanvas.beginStream; the program follows through feed().
    private static func startScript(canvas: CGSize, widthInPoints: CGFloat) -> String {
        "try { HeyMateCanvas.begin({w: \(Int(canvas.width)), h: \(Int(canvas.height)), width: \(Int(widthInPoints)), ink: '#3380FF'}); } catch (e) { console.error('explainer', e); }"
    }

    private static let page = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline' https://fonts.googleapis.com; font-src https://fonts.gstatic.com; img-src https: data:">
    <link href="https://fonts.googleapis.com/css2?family=Patrick+Hand&family=Barlow:wght@400;600&display=swap" rel="stylesheet">
    <style>html,body{margin:0;background:transparent;overflow:hidden;height:100%}</style>
    </head><body></body></html>
    """
}

/// Takes the first click, so a card or figure answers without the overlay being made key first.
private final class ExplainerWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class ExplainerInputPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class ExplainerInputView: NSView {
    var onInput: ((String, NSEvent) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onInput?("down", event) }
    override func mouseDragged(with event: NSEvent) { onInput?("move", event) }
    override func mouseUp(with event: NSEvent) { onInput?("up", event) }
    override func scrollWheel(with event: NSEvent) { onInput?("wheel", event) }
}

/// WKUserContentController keeps its handlers strongly; this keeps the overlay from being held by its own page.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

/// Finds the picture for a drawing's photo() from free sources with no key:
/// a news or profile page's own preview picture ("page: url :: name"), else Wikipedia's picture for the thing (skipped for
/// "web:", something new), else Openverse's openly licensed images.
nonisolated enum ExplainerPhotoFinder {
    static func find(_ query: String) async -> URL? {
        var rest = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.lowercased().hasPrefix("nopeople:") { rest = String(rest.dropFirst(9)).trimmingCharacters(in: .whitespaces) }
        if rest.lowercased().hasPrefix("page:") {
            let parts = rest.dropFirst(5).components(separatedBy: " :: ")
            let page = parts.first?.trimmingCharacters(in: .whitespaces) ?? ""
            let name = parts.dropFirst().joined(separator: " :: ")
            if let url = await pagePicture(page, of: name) { return url }
            return await find(name)
        }
        let web = rest.lowercased().hasPrefix("web:")
        let name = web ? String(rest.dropFirst(4)).trimmingCharacters(in: .whitespaces) : rest
        guard !name.isEmpty else { return nil }
        if !web, let url = await wikipediaPicture(name) { return url }
        return await openversePicture(name)
    }

    private static func json(_ url: URL) async -> [String: Any]? {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("HeyMate/1.0 (macOS; drawing photos)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The lead picture of the Wikipedia article that best matches the name.
    /// With more than one candidate, a lower-ranked article counts only when
    /// its title shares the name's first word (a disambiguation page often
    /// ranks first with no picture).
    static func wikipediaPicture(_ name: String, candidates: Int = 1) async -> URL? {
        var parts = URLComponents(string: "https://en.wikipedia.org/w/api.php")!
        parts.queryItems = [.init(name: "action", value: "query"), .init(name: "generator", value: "search"),
                            .init(name: "gsrsearch", value: name), .init(name: "gsrlimit", value: String(max(1, candidates))),
                            .init(name: "prop", value: "pageimages"), .init(name: "piprop", value: "thumbnail"),
                            .init(name: "pithumbsize", value: "800"), .init(name: "format", value: "json")]
        guard let url = parts.url, let body = await json(url), let query = body["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any] else { return nil }
        let fold = { (text: String) in text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let firstWord = fold(name).split(separator: " ").first.map(String.init) ?? ""
        let ranked = pages.values.compactMap { $0 as? [String: Any] }
            .sorted { ($0["index"] as? Int ?? .max) < ($1["index"] as? Int ?? .max) }
        for (rank, page) in ranked.enumerated() {
            if rank > 0, !fold(page["title"] as? String ?? "").contains(firstWord) { continue }
            if let thumbnail = page["thumbnail"] as? [String: Any], let source = thumbnail["source"] as? String { return URL(string: source) }
        }
        return nil
    }

    private static func openversePicture(_ name: String) async -> URL? {
        var parts = URLComponents(string: "https://api.openverse.org/v1/images/")!
        parts.queryItems = [.init(name: "q", value: name), .init(name: "page_size", value: "1")]
        guard let url = parts.url, let body = await json(url), let results = body["results"] as? [[String: Any]],
              let first = results.first else { return nil }
        return ((first["thumbnail"] as? String) ?? (first["url"] as? String)).flatMap(URL.init(string:))
    }

    /// A web page's own preview picture (its og:image). A profile page counts only when its title or bio names the person:
    /// a guessed handle can belong to someone else, and a stranger's face is worse than a grey frame.
    private static func pagePicture(_ address: String, of name: String = "") async -> URL? {
        guard let page = URL(string: address), let scheme = page.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        var request = URLRequest(url: page, timeoutInterval: 8)
        request.setValue("Mozilla/5.0 (Macintosh) HeyMate/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let html = String(data: data.prefix(400_000), encoding: .utf8) ?? String(data: data.prefix(400_000), encoding: .isoLatin1),
              let image = meta("og:image", in: html) else { return nil }
        if isProfile(page), !names(name, meta("og:title", in: html), meta("og:description", in: html)) { return nil }
        return URL(string: image, relativeTo: page)?.absoluteURL
    }

    private static func meta(_ property: String, in html: String) -> String? {
        let key = NSRegularExpression.escapedPattern(for: property)
        guard let regex = try? NSRegularExpression(pattern: #"<meta[^>]+(?:property|name)=["']"# + key + #"["'][^>]*content=["']([^"']+)["']|<meta[^>]+content=["']([^"']+)["'][^>]*(?:property|name)=["']"# + key + #"["']"#, options: .caseInsensitive),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) else { return nil }
        for group in 1...2 {
            if let range = Range(match.range(at: group), in: html) { return String(html[range]) }
        }
        return nil
    }

    static func isProfile(_ page: URL) -> Bool {
        let host = (page.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        return ["x.com", "twitter.com", "github.com", "instagram.com", "threads.net", "linkedin.com", "bsky.app"].contains(host)
    }

    /// Whether a profile's title or bio shares a whole word with the name asked for, its @handle left out.
    static func names(_ name: String, _ texts: String?...) -> Bool {
        func words(_ text: String) -> Set<String> {
            let plain = text.replacingOccurrences(of: #"@\w+"#, with: " ", options: .regularExpression)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return Set(plain.components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 3 })
        }
        let asked = words(name)
        guard !asked.isEmpty else { return true }
        return texts.compactMap { $0 }.contains { !words($0).isDisjoint(with: asked) }
    }
}

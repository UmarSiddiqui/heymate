import AppKit
import ApplicationServices
import Carbon
import Foundation

/// A mark follows a concrete accessibility element within its scroll area.
/// Quartz coordinates increase downward, just like the drawing canvas.
struct ScreenAnnotationAnchor {
    let application: AXUIElement
    let element: AXUIElement
    let viewports: [AXUIElement]
    let initialFrame: CGRect
    let point: CGPoint
    let markBounds: CGRect
    let textRange: CFRange?
    var tracksPage = false
    var appliedOffset: CGPoint = .zero
    var appliedOpacity = 1.0

    static func isPageScrollKey(_ keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return false }
        switch Int(keyCode) {
        case kVK_PageUp, kVK_PageDown, kVK_Home, kVK_End: return true
        default: return false
        }
    }

    enum Position {
        case visible(offset: CGPoint, opacity: Double)
        case hidden
        case invalid
    }

    struct EditableTarget {
        let application: AXUIElement
        let element: AXUIElement

        static func at(_ point: CGPoint, pid: pid_t) -> Self? {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.025)
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
                  var node = hit else { return nil }
            for _ in 0..<5 {
                let role = attribute(node, kAXRoleAttribute) as? String
                if role == "AXTextField" || role == "AXTextArea" || role == "AXComboBox" {
                    return Self(application: app, element: node)
                }
                guard let parent = attribute(node, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID()
                else { return nil }
                node = parent as! AXUIElement
            }
            return nil
        }

        func hasFocus() -> Bool {
            guard let raw = attribute(application, kAXFocusedUIElementAttribute),
                  CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
            return isWithin(raw as! AXUIElement, element)
        }
    }

    /// Local-only evidence from the frame sent to the model. AX elements are
    /// kept on the main actor and never enter the screenshot or prompt.
    @MainActor
    struct Capture {
        let application: AXUIElement
        let window: AXUIElement
        let pid: pid_t
        let windowFrame: CGRect
        let title: String?
        let document: String?
        let landmarks: [ScreenAnnotationAnchor]
        var webDocument: WebDocument? = nil
        var browserTab: AXUIElement? = nil

        @MainActor
        struct WebDocument {
            let area: AXUIElement
            let address: String

            func matches() -> Bool {
                matches(role: attribute(area, kAXRoleAttribute) as? String,
                        isHidden: attribute(area, "AXHidden") as? Bool,
                        currentAddress: Capture.address(of: area, attributeName: kAXURLAttribute))
            }

            func matches(role: String?, isHidden: Bool?, currentAddress: String?) -> Bool {
                role == "AXWebArea" && isHidden != true && address == currentAddress
            }
        }

        static func read(pid: pid_t, frame: CGRect) -> Self? {
            guard AXIsProcessTrusted() else { return nil }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.025)
            guard let window = focusedWindow(app), let bounds = ScreenAnnotationAnchor.frame(of: window),
                  sameWindow(bounds, frame) else { return nil }
            let deadline = ContinuousClock.now + .milliseconds(120)
            var queue = [(node: window, viewports: [AXUIElement](), clip: bounds)]
            var index = 0
            var landmarks: [ScreenAnnotationAnchor] = []
            var webDocument: WebDocument?
            var browserTab: AXUIElement?
            while index < queue.count, index < 128, .now < deadline {
                let (node, enclosing, clip) = queue[index]
                index += 1
                let role = attribute(node, kAXRoleAttribute) as? String ?? ""
                let rect = ScreenAnnotationAnchor.frame(of: node)
                if let rect, !rect.isEmpty, !rect.intersects(clip) { continue }
                if role == "AXWebArea" {
                    guard attribute(node, "AXHidden") as? Bool != true else { continue }
                    if webDocument == nil, let address = address(of: node, attributeName: kAXURLAttribute) {
                        webDocument = WebDocument(area: node, address: address)
                    }
                }
                if browserTab == nil, role == "AXRadioButton",
                   attribute(node, kAXSubroleAttribute) as? String == "AXTabButton",
                   attribute(node, kAXSelectedAttribute) as? Bool == true {
                    browserTab = node
                }
                let isViewport = ["AXScrollArea", "AXWebArea"].contains(role)
                let viewports = isViewport ? enclosing + [node] : enclosing
                let nextClip = isViewport ? rect.map { $0.intersection(clip) } ?? clip : clip
                let available = max(0, 128 - queue.count)
                var rawChildren: CFArray?
                var children: [AXUIElement] = []
                let result = available > 0
                    ? AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, available, &rawChildren)
                    : .failure
                if result == .success { children = rawChildren as? [AXUIElement] ?? [] }
                for child in children { queue.append((child, viewports, nextClip)) }
                let isPage = role == "AXPage"
                if !enclosing.isEmpty, let rect, !rect.isEmpty, clip.intersects(rect),
                   !role.isEmpty, !["AXWindow", "AXWebArea", "AXScrollArea", "AXGroup", "AXScrollBar", "AXTextArea"].contains(role),
                   isPage || children.isEmpty || ["AXButton", "AXLink", "AXTextField", "AXCheckBox", "AXPopUpButton"].contains(role) {
                    landmarks.append(.init(application: app, element: node, viewports: enclosing,
                        initialFrame: rect, point: .zero, markBounds: clip, textRange: nil, tracksPage: isPage))
                }
            }
            guard !landmarks.isEmpty else { return nil }
            return Self(application: app, window: window, pid: pid, windowFrame: bounds,
                        title: attribute(window, kAXTitleAttribute) as? String,
                        document: address(of: window, attributeName: kAXDocumentAttribute),
                        landmarks: landmarks, webDocument: webDocument, browserTab: browserTab)
        }

        static func focusedWindowFrame(pid: pid_t) -> CGRect? {
            guard AXIsProcessTrusted() else { return nil }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.025)
            return focusedWindow(app).flatMap(ScreenAnnotationAnchor.frame(of:))
        }

        @MainActor
        struct FocusedWindowIdentity {
            let application: AXUIElement
            let window: AXUIElement
            let title: String?
            let document: String?
            let frame: CGRect?

            func matches() -> Bool {
                guard let current = Capture.focusedWindow(application), CFEqual(window, current) else { return false }
                return title == attribute(current, kAXTitleAttribute) as? String
                    && document == Capture.address(of: current, attributeName: kAXDocumentAttribute)
            }
        }

        static func focusedWindowIdentity(pid: pid_t) -> FocusedWindowIdentity? {
            guard AXIsProcessTrusted() else { return nil }
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, 0.025)
            guard let window = focusedWindow(application) else { return nil }
            return FocusedWindowIdentity(application: application, window: window,
                title: attribute(window, kAXTitleAttribute) as? String,
                document: address(of: window, attributeName: kAXDocumentAttribute),
                frame: ScreenAnnotationAnchor.frame(of: window))
        }

        func matchesFocusedWindow(pid: pid_t?) -> Bool {
            guard isFocusedWindow(pid: pid),
                  let frame = ScreenAnnotationAnchor.frame(of: window), Self.sameWindow(windowFrame, frame),
                  matchesPage() else { return false }
            return true
        }

        /// The same tab can navigate as a direct result of the guided click.
        func matchesWalkthroughSurface(pid: pid_t?) -> Bool {
            if let browserTab {
                return isFocusedWindow(pid: pid)
                    && attribute(browserTab, kAXSelectedAttribute) as? Bool == true
            }
            if webDocument != nil { return matchesFocusedWindow(pid: pid) }
            return pid == self.pid
        }

        func isFocusedWindow(pid: pid_t?) -> Bool {
            guard pid == self.pid, let current = Self.focusedWindow(application) else { return false }
            return CFEqual(window, current)
        }

        func matchesPage() -> Bool {
            title == attribute(window, kAXTitleAttribute) as? String
                && document == Self.address(of: window, attributeName: kAXDocumentAttribute)
                && webDocument?.matches() != false
        }

        func pdfPageMoved() -> Bool {
            guard let page = landmarks.first(where: \.tracksPage) else { return false }
            guard let current = ScreenAnnotationAnchor.frame(of: page.element) else { return true }
            return !Self.sameWindow(page.initialFrame, current)
        }

        var hasPDFPages: Bool { landmarks.contains(where: \.tracksPage) }

        func pdfPageAnchor(at point: CGPoint, markBounds: CGRect) -> ScreenAnnotationAnchor? {
            let pages = landmarks.filter {
                $0.tracksPage && $0.initialFrame.contains(markBounds) && $0.markBounds.contains(point)
            }
            guard pages.count == 1, let page = pages.first, page.initialFrame.contains(point) else { return nil }
            return ScreenAnnotationAnchor(application: application, element: page.element, viewports: page.viewports,
                initialFrame: page.initialFrame, point: point, markBounds: markBounds, textRange: nil, tracksPage: true)
        }

        func anchor(at point: CGPoint, markBounds: CGRect) -> ScreenAnnotationAnchor? {
            let candidates = landmarks.filter {
                $0.initialFrame.contains(point) && $0.markBounds.contains(point)
                    && (!$0.tracksPage || $0.initialFrame.contains(markBounds))
            }
            guard let match = candidates.min(by: { $0.initialFrame.width * $0.initialFrame.height < $1.initialFrame.width * $1.initialFrame.height }) else { return nil }
            let tied = candidates.filter { $0.initialFrame == match.initialFrame && !CFEqual($0.element, match.element) }
            guard tied.isEmpty else { return nil }
            return ScreenAnnotationAnchor(application: application, element: match.element, viewports: match.viewports,
                initialFrame: match.initialFrame, point: point, markBounds: markBounds, textRange: nil, tracksPage: match.tracksPage)
        }

        func resolveAppKitPoint(_ point: CGPoint) -> CGPoint? {
            guard let primary = NSScreen.screens.first else { return nil }
            let quartzPoint = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
            let bounds = CGRect(x: quartzPoint.x - 2, y: quartzPoint.y - 2, width: 4, height: 4)
            guard let anchor = anchor(at: quartzPoint, markBounds: bounds), let frames = anchor.viewportFrames(),
                  case .visible(let offset, _) = anchor.position(in: ScreenAnnotationAnchor.clippedViewport(frames)) else { return nil }
            return CGPoint(x: point.x + offset.x, y: point.y - offset.y)
        }

        private static func focusedWindow(_ app: AXUIElement) -> AXUIElement? {
            guard let raw = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return (raw as! AXUIElement)
        }

        private static func address(of element: AXUIElement, attributeName: String) -> String? {
            let raw = attribute(element, attributeName)
            return (raw as? URL)?.absoluteString ?? raw as? String
        }

        static func sameWindow(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3
                && abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
        }
    }

    static func find(in application: AXUIElement, window: AXUIElement, at center: CGPoint, markBounds: CGRect) -> Self? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(application, Float(center.x), Float(center.y), &hit) == .success,
              let element = hit, let elementFrame = frame(of: element), elementFrame.contains(center),
              let role = attribute(element, kAXRoleAttribute) as? String,
              !["AXWindow", "AXWebArea", "AXScrollArea", "AXGroup", "AXScrollBar"].contains(role) else { return nil }
        let textRange: CFRange?
        let bounds: CGRect
        if role == "AXTextArea" {
            // TextEdit exposes one element for the whole document. Its frame
            // may stay fixed even while every visible glyph moves.
            guard let range = range(at: center, in: element), let glyph = frame(of: range, in: element),
                  glyph.insetBy(dx: -3, dy: -3).contains(center) else { return nil }
            textRange = range
            bounds = glyph
        } else {
            textRange = nil
            bounds = elementFrame
        }

        var node = element
        var viewports: [AXUIElement] = []
        for _ in 0..<14 {
            guard let parent = attribute(node, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            node = parent as! AXUIElement
            if CFEqual(node, window) {
                guard !viewports.isEmpty, role != "AXPage" || bounds.contains(markBounds) else { return nil }
                return Self(application: application, element: element, viewports: viewports,
                            initialFrame: bounds, point: center, markBounds: markBounds, textRange: textRange, tracksPage: role == "AXPage")
            }
            if let role = attribute(node, kAXRoleAttribute) as? String, ["AXScrollArea", "AXWebArea"].contains(role),
               let viewport = frame(of: node), viewport.contains(center), bounds.width > 0, bounds.height > 2 {
                viewports.append(node)
            }
        }
        return nil
    }

    func viewportFrames() -> [CGRect]? {
        let frames = viewports.compactMap { Self.frame(of: $0) }
        return !frames.isEmpty && frames.count == viewports.count ? frames : nil
    }

    static func clippedViewport(_ frames: [CGRect]) -> CGRect {
        frames.dropFirst().reduce(frames.first ?? .null) { $0.intersection($1) }
    }

    static func isClipped(_ current: CGRect, comparedTo original: CGRect, by viewport: CGRect) -> Bool {
        let tolerance: CGFloat = 2
        let horizontal = current.width < original.width - tolerance
            && (abs(current.minX - viewport.minX) <= tolerance || abs(current.maxX - viewport.maxX) <= tolerance)
        let vertical = current.height < original.height - tolerance
            && (abs(current.minY - viewport.minY) <= tolerance || abs(current.maxY - viewport.maxY) <= tolerance)
        return horizontal || vertical
    }

    /// Restores the hidden extent only when one edge explains each shortened axis.
    static func unclippedFrame(_ current: CGRect, original: CGRect, viewport: CGRect) -> CGRect? {
        func origin(_ start: CGFloat, _ end: CGFloat, _ length: CGFloat, _ fullLength: CGFloat,
                    _ viewportStart: CGFloat, _ viewportEnd: CGFloat) -> CGFloat? {
            if abs(length - fullLength) <= 2 { return start }
            guard length < fullLength else { return nil }
            let startsAtEdge = abs(start - viewportStart) <= 2
            let endsAtEdge = abs(end - viewportEnd) <= 2
            guard startsAtEdge != endsAtEdge else { return nil }
            return startsAtEdge ? end - fullLength : start
        }
        guard let x = origin(current.minX, current.maxX, current.width, original.width, viewport.minX, viewport.maxX),
              let y = origin(current.minY, current.maxY, current.height, original.height, viewport.minY, viewport.maxY) else {
            return nil
        }
        return CGRect(x: x, y: y, width: original.width, height: original.height)
    }

    static func visiblePlacement(target: CGRect, mark: CGRect, point: CGPoint, viewport: CGRect,
                                 allowsPartialVisibility: Bool) -> (probe: CGPoint, opacity: Double)? {
        let clip = allowsPartialVisibility ? viewport : viewport.insetBy(dx: -2, dy: -2)
        let visibleTarget = target.intersection(clip)
        let visibleMark = mark.intersection(clip)
        guard !visibleTarget.isEmpty, !visibleMark.isEmpty else { return nil }
        let probe: CGPoint
        if allowsPartialVisibility {
            // A translated center can be barely inside a clipped strip.
            // Hit the center of that strip instead of testing near its edge.
            probe = CGPoint(
                x: visibleTarget.width < target.width || !(visibleTarget.minX..<visibleTarget.maxX).contains(point.x)
                    ? visibleTarget.midX : point.x,
                y: visibleTarget.height < target.height || !(visibleTarget.minY..<visibleTarget.maxY).contains(point.y)
                    ? visibleTarget.midY : point.y
            )
        } else {
            guard clip.contains(point) else { return nil }
            probe = point
        }
        let targetCoverage = visibleTarget.width * visibleTarget.height / (target.width * target.height)
        let markCoverage = visibleMark.width * visibleMark.height / (mark.width * mark.height)
        return (probe, min(1, Double(min(targetCoverage, markCoverage))))
    }

    /// Chromium exposes some overflow regions as generic groups. Only use a
    /// group as a clip when its edge accounts for the shortened target frame.
    private func browserClip(for current: CGRect, within viewport: CGRect) -> CGRect {
        var clip = viewport
        var node = element
        for _ in 0..<14 {
            guard let parent = Self.attribute(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            node = parent as! AXUIElement
            let role = Self.attribute(node, kAXRoleAttribute) as? String
            if role == "AXWebArea" { return clip }
            if role == "AXGroup", let frame = Self.frame(of: node),
               frame.insetBy(dx: -2, dy: -2).contains(current),
               Self.isClipped(current, comparedTo: initialFrame, by: frame) {
                clip = clip.intersection(frame)
            }
        }
        return viewport
    }

    /// A size change can be reflow or zoom. Keep the mark only for translation.
    func position(in viewport: CGRect, allowsPartialVisibility: Bool = false) -> Position {
        let frame = if let textRange { Self.frame(of: textRange, in: element) } else { Self.frame(of: element) }
        // Some document views only expose frames for currently visible content.
        guard let current = frame, !current.isEmpty else { return .hidden }
        guard current.intersects(viewport.insetBy(dx: -2, dy: -2)) else { return .hidden }
        let target: CGRect
        let clip: CGRect
        if abs(current.width - initialFrame.width) <= 2, abs(current.height - initialFrame.height) <= 2 {
            target = current
            clip = viewport
        } else {
            clip = browserClip(for: current, within: viewport)
            guard Self.isClipped(current, comparedTo: initialFrame, by: clip) else { return .invalid }
            guard allowsPartialVisibility, let restored = Self.unclippedFrame(current, original: initialFrame, viewport: clip) else {
                return .hidden
            }
            target = restored
        }
        let offset = CGPoint(x: target.minX - initialFrame.minX, y: target.minY - initialFrame.minY)
        let bounds = markBounds.offsetBy(dx: offset.x, dy: offset.y)
        // Chromium can expose an overflow container as a generic group.
        // Confirm the translated anchor is still visible inside any such clip.
        let translated = CGPoint(x: point.x + offset.x, y: point.y + offset.y)
        guard let placement = Self.visiblePlacement(target: tracksPage ? bounds : target, mark: bounds, point: translated, viewport: clip,
                                                    allowsPartialVisibility: allowsPartialVisibility) else { return .hidden }
        // PDF hit tests may return a generic group for a visible strip.
        // Use the captured page and viewport geometry for page-bound marks.
        if tracksPage { return .visible(offset: offset, opacity: placement.opacity) }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(application, Float(placement.probe.x), Float(placement.probe.y), &hit) == .success,
              let hit else { return .hidden }
        let hitsTarget = Self.isWithin(hit, element) || (placement.probe == translated && Self.isWithin(element, hit))
        // During a pan, Chrome can hit the overflow group before the target's
        // hit region catches up. Ignore the 1-point frame it can report for
        // a target that is fully clipped.
        let hitsClippingAncestor = !hitsTarget && allowsPartialVisibility && clip != viewport
            && current.width > 2 && current.height > 2
            && current.contains(placement.probe) && Self.attribute(hit, kAXRoleAttribute) as? String == "AXGroup"
            && Self.isWithin(element, hit, allowsGroup: true)
        guard hitsTarget || hitsClippingAncestor else { return .hidden }
        return .visible(offset: offset, opacity: placement.opacity)
    }

    private static func range(at point: CGPoint, in element: AXUIElement) -> CFRange? {
        var point = point
        var range = CFRange()
        guard let parameter = AXValueCreate(.cgPoint, &point),
              let raw = parameterizedAttribute(element, kAXRangeForPositionParameterizedAttribute, parameter),
              AXValueGetValue(raw, .cfRange, &range), range.location >= 0 else { return nil }
        return CFRange(location: range.location, length: 1)
    }

    private static func frame(of range: CFRange, in element: AXUIElement) -> CGRect? {
        var range = range
        var rect = CGRect.zero
        guard let parameter = AXValueCreate(.cfRange, &range),
              let raw = parameterizedAttribute(element, kAXBoundsForRangeParameterizedAttribute, parameter),
              AXValueGetValue(raw, .cgRect, &rect),
              [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) else { return nil }
        return rect
    }

    private static func parameterizedAttribute(_ element: AXUIElement, _ name: String, _ parameter: AXValue) -> AXValue? {
        var raw: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        return (raw as! AXValue)
    }

    private static func isWithin(_ element: AXUIElement, _ ancestor: AXUIElement, allowsGroup: Bool = false) -> Bool {
        var current = element
        for _ in 0..<5 {
            if CFEqual(current, ancestor) {
                let role = attribute(ancestor, kAXRoleAttribute) as? String ?? ""
                return CFEqual(element, ancestor) || (allowsGroup && role == "AXGroup")
                    || !["AXScrollArea", "AXWebArea", "AXGroup", "AXWindow", "AXPage"].contains(role)
            }
            guard let parent = attribute(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            current = parent as! AXUIElement
        }
        return false
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let dimensions = attribute(element, kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size),
              [origin.x, origin.y, size.width, size.height].allSatisfy(\.isFinite) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }
}

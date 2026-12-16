//
//  DriveTargetCheck.swift
//  HeyMate
//
//  A drive reads the window, asks the model what to do, then acts. Pages
//  move in between: a list reloads, a banner slides in, a dialog closes.
//  Right before a press, a keystroke into a field or a drag, the driver
//  reads the target again and compares it with what the model was shown.
//  If it moved, changed or went away, the step is skipped and the drive
//  looks at the window again instead of clicking whatever is there now.
//

import CoreGraphics
import Foundation

/// What a drive target looks like right now, read just before acting.
nonisolated struct DriveTargetObservation: Equatable, Sendable {
    let role: String
    let label: String
    let value: String?
    let frame: CGRect
    let isEnabled: Bool

    init(role: String, label: String, value: String?, frame: CGRect, isEnabled: Bool) {
        self.role = role
        self.label = label
        self.value = value
        self.frame = frame
        self.isEnabled = isEnabled
    }

    /// A target found again in a fresh read of the window.
    init(_ element: DriveElement, isEnabled: Bool = true) {
        self.init(role: element.role, label: element.label, value: element.value, frame: element.frame, isEnabled: isEnabled)
    }
}

/// The result of comparing a target with how it looks now.
nonisolated enum DriveTargetCheck: Equatable, Sendable {
    case unchanged
    case gone
    case moved(points: Int)
    case resized
    case relabeled(to: String)
    case disabled
    case valueChanged

    /// How far, in points, the target's center or size may shift and still
    /// count as the same place. Small enough that a neighbouring row or
    /// button (usually 20 points or more away) never passes for it.
    static let positionTolerance: CGFloat = 4

    var isSafeToAct: Bool { self == .unchanged }

    /// Read in the drive's history, so the model knows why it was skipped.
    var reason: String {
        switch self {
        case .unchanged: return "it was unchanged"
        case .gone: return "it was no longer in the window"
        case .moved(let points): return "it moved \(points) points"
        case .resized: return "it changed size"
        case .relabeled(let label): return "its label changed to \"\(DriveEngine.clipped(label, to: 60))\""
        case .disabled: return "it was turned off (disabled)"
        case .valueChanged: return "its state changed"
        }
    }

    /// Compares the target the model chose with how it looks now.
    ///
    /// A text field's value may differ (typing replaces it anyway); any other
    /// control's text value counts where the driver reads one, because a
    /// control whose state changed since the read may now do something else.
    static func compare(_ planned: DriveElement, with current: DriveTargetObservation?) -> DriveTargetCheck {
        guard let current else { return .gone }
        guard current.role == planned.role else { return .gone }
        guard current.isEnabled else { return .disabled }
        if normalized(current.label) != normalized(planned.label) { return .relabeled(to: current.label) }
        let shift = hypot(current.frame.midX - planned.frame.midX, current.frame.midY - planned.frame.midY)
        if shift > positionTolerance { return .moved(points: Int(shift.rounded())) }
        if abs(current.frame.width - planned.frame.width) > positionTolerance
            || abs(current.frame.height - planned.frame.height) > positionTolerance {
            return .resized
        }
        if !planned.isTextEntry, normalized(current.value ?? "") != normalized(planned.value ?? "") {
            return .valueChanged
        }
        return .unchanged
    }

    /// Finds the target again in a fresh read of the window, for drivers
    /// whose element handles don't outlive one read. The same role and label
    /// nearest to where it was; failing that, whatever of the same role now
    /// sits on that exact spot, so a relabel is reported as one.
    static func counterpart(of planned: DriveElement, in elements: [DriveElement]) -> DriveElement? {
        func distance(_ element: DriveElement) -> CGFloat {
            hypot(element.frame.midX - planned.frame.midX, element.frame.midY - planned.frame.midY)
        }
        let sameControl = elements.filter {
            $0.role == planned.role && normalized($0.label) == normalized(planned.label)
        }
        if let nearest = sameControl.min(by: { distance($0) < distance($1) }) { return nearest }
        return elements
            .filter { $0.role == planned.role && distance($0) <= positionTolerance }
            .min(by: { distance($0) < distance($1) })
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Thrown instead of acting when the target changed since the window was
/// read. The drive logs it as skipped and looks again; it is not a failure.
nonisolated struct DriveTargetChangedError: LocalizedError, Equatable {
    let label: String
    let check: DriveTargetCheck

    var errorDescription: String? {
        "skipped \"\(DriveEngine.clipped(label, to: 60))\" because \(check.reason) since the window was read"
    }
}

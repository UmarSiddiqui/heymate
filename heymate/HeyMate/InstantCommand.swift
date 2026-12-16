//
//  InstantCommand.swift
//  HeyMate
//
//  Everyday moves that need no model call: scroll, page, switch tabs, zoom,
//  back and forward, reload, find. They go straight to the app in
//  front as a keystroke or a scroll, in well under a second, the same way
//  "open Safari" and "volume up" already do.
//
//  Only exact short phrases count, so a question that happens to contain
//  "back" or "find" still goes to Talk. Nothing here closes, quits, sends
//  or deletes. "Again" and "a little more" repeat the last instant command,
//  but only for a short while after it ran.
//

import AppKit
import CoreGraphics
import Foundation

nonisolated enum InstantCommand: String, Equatable, CaseIterable, Sendable {
    case scrollDown, scrollUp, pageDown, pageUp, top, bottom
    case nextTab, previousTab, newTab
    case zoomIn, zoomOut, actualSize
    case back, forward, reload, find

    /// What reaches the app.
    enum Input: Equatable {
        case scroll(lines: Int32)
        case keys(keyCode: CGKeyCode, flags: CGEventFlags)
    }

    /// How long "again" keeps meaning the last instant command.
    static let repeatWindow: TimeInterval = 30

    /// Lines per "scroll down".
    static let scrollLines: Int32 = 6

    private static let phrases: [InstantCommand: Set<String>] = [
        .scrollDown: ["scroll down", "scroll down a bit", "scroll down a little", "scroll a bit", "scroll"],
        .scrollUp: ["scroll up", "scroll up a bit", "scroll up a little"],
        .pageDown: ["page down", "next page", "scroll down a lot", "scroll down a page"],
        .pageUp: ["page up", "previous page", "scroll up a lot", "scroll up a page"],
        .top: ["go to the top", "scroll to the top", "back to the top", "top of the page", "go to top", "scroll to top"],
        .bottom: ["go to the bottom", "scroll to the bottom", "bottom of the page", "go to bottom", "scroll to bottom"],
        .nextTab: ["next tab", "go to the next tab", "switch to the next tab", "tab right"],
        .previousTab: ["previous tab", "go to the previous tab", "switch to the previous tab", "tab left"],
        .newTab: ["new tab", "open a new tab", "open new tab"],
        .zoomIn: ["zoom in", "make it bigger", "bigger text"],
        .zoomOut: ["zoom out", "make it smaller", "smaller text"],
        .actualSize: ["reset zoom", "actual size", "normal size"],
        .back: ["go back", "back", "go back a page"],
        .forward: ["go forward", "go forward a page"],
        .reload: ["reload", "refresh", "reload the page", "refresh the page", "reload this page", "refresh this page"],
        .find: ["find on page", "find on this page", "search this page", "find in page"],
    ]

    private static let repeatPhrases: Set<String> = [
        "again", "do that again", "do it again", "once more", "one more time",
        "more", "a little more", "a bit more", "keep going", "again please",
    ]

    /// `normalized` is text from `SpokenText.normalizedSpokenCommandText`.
    static func parse(_ normalized: String) -> InstantCommand? {
        let text = trimmingPoliteness(normalized)
        return allCases.first { phrases[$0]?.contains(text) == true }
    }

    static func isRepeatPhrase(_ normalized: String) -> Bool {
        repeatPhrases.contains(trimmingPoliteness(normalized))
    }

    private static func trimmingPoliteness(_ text: String) -> String {
        var words = text.split(separator: " ").map(String.init)
        if words.first == "please" { words.removeFirst() }
        if words.last == "please", words.count > 1 { words.removeLast() }
        return words.joined(separator: " ")
    }

    var input: Input {
        // Virtual key codes are US-layout positions, which is what CGEvent
        // means regardless of the person's input source.
        switch self {
        case .scrollDown: return .scroll(lines: -Self.scrollLines)
        case .scrollUp: return .scroll(lines: Self.scrollLines)
        case .pageDown: return .keys(keyCode: 121, flags: [])
        case .pageUp: return .keys(keyCode: 116, flags: [])
        case .top: return .keys(keyCode: 126, flags: .maskCommand)
        case .bottom: return .keys(keyCode: 125, flags: .maskCommand)
        case .nextTab: return .keys(keyCode: 48, flags: .maskControl)
        case .previousTab: return .keys(keyCode: 48, flags: [.maskControl, .maskShift])
        case .newTab: return .keys(keyCode: 17, flags: .maskCommand)
        case .zoomIn: return .keys(keyCode: 24, flags: .maskCommand)
        case .zoomOut: return .keys(keyCode: 27, flags: .maskCommand)
        case .actualSize: return .keys(keyCode: 29, flags: .maskCommand)
        case .back: return .keys(keyCode: 33, flags: .maskCommand)
        case .forward: return .keys(keyCode: 30, flags: .maskCommand)
        case .reload: return .keys(keyCode: 15, flags: .maskCommand)
        case .find: return .keys(keyCode: 3, flags: .maskCommand)
        }
    }

    var spokenAcknowledgement: String {
        switch self {
        case .scrollDown, .pageDown: return "scrolled down."
        case .scrollUp, .pageUp: return "scrolled up."
        case .top: return "at the top."
        case .bottom: return "at the bottom."
        case .nextTab: return "next tab."
        case .previousTab: return "previous tab."
        case .newTab: return "new tab."
        case .zoomIn: return "zoomed in."
        case .zoomOut: return "zoomed out."
        case .actualSize: return "zoom reset."
        case .back: return "went back."
        case .forward: return "went forward."
        case .reload: return "reloaded."
        case .find: return "find is open."
        }
    }

    /// Sends the command to the app in front. False when HeyMate itself is
    /// in front (the keys would land in HeyMate) or Accessibility is off.
    @MainActor
    func perform() -> Bool {
        guard AccessibilityElementFinder.isAccessibilityTrusted,
              let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            return false
        }
        switch input {
        case .scroll(let lines):
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                      wheel1: lines, wheel2: 0, wheel3: 0) else { return false }
            Self.post(event)
        case .keys(let keyCode, let flags):
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else { return false }
            down.flags = flags
            up.flags = flags
            Self.post(down)
            Self.post(up)
        }
        InstantCommandMemory.shared.record(self)
        return true
    }

    private static func post(_ event: CGEvent) {
        // Tagged like every other synthesized event, so take-back watchers
        // never mistake it for the person's own hand.
        event.setIntegerValueField(.eventSourceUserData, value: ComputerUseExecutor.synthesizedEventTag)
        event.post(tap: .cghidEventTap)
    }
}

/// The last instant command and when it ran, for "again".
nonisolated final class InstantCommandMemory: @unchecked Sendable {
    static let shared = InstantCommandMemory()

    private let lock = NSLock()
    private var last: (command: InstantCommand, at: Date)?

    func record(_ command: InstantCommand, at date: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        last = (command, date)
    }

    func recent(now: Date = Date()) -> InstantCommand? {
        lock.lock(); defer { lock.unlock() }
        guard let last, now.timeIntervalSince(last.at) <= InstantCommand.repeatWindow else { return nil }
        return last.command
    }
}

//
//  AppNotes.swift
//  HeyMate
//
//  Short tips about an app's own screens (where Send is, which shortcut
//  opens what) that heyMate reads before it clicks or types in that app.
//  A few are built in; the person can add their own in a plain text file.
//
//  Notes are tips, never orders: the drive's "never press" list and every
//  approval still apply.
//

import AppKit
import Foundation

nonisolated enum AppNotes {
    nonisolated struct BuiltIn: Sendable {
        let name: String
        let tips: [String]
    }

    /// Most tips kept for one app, and the longest tip, so a long notes
    /// file can't crowd out the rest of a prompt.
    static let maximumTipsPerApp = 12
    static let maximumTipLength = 240

    /// Built-in tips, by bundle identifier.
    static let builtIn: [String: BuiltIn] = [
        "com.apple.mail": BuiltIn(name: "Mail", tips: [
            "⌘N opens a new message: the To, Cc and Subject fields come first, then the body.",
            "Send is the paper-plane button at the left of the message window's toolbar (⌘⇧D). Only press it when sending is the goal and was approved.",
            "Reply is ⌘R, Reply All ⌘⇧R and Forward ⌘⇧F, all on the selected message.",
        ]),
        "com.apple.MobileSMS": BuiltIn(name: "Messages", tips: [
            "Pick the conversation in the sidebar first and check the name at the top before typing.",
            "The message field is at the bottom. Return sends at once, so type the whole message first.",
        ]),
        "com.apple.Safari": BuiltIn(name: "Safari", tips: [
            "⌘L selects the address bar, ⌘T opens a new tab and ⌘F finds text on the page.",
            "Web pages often name few elements; a screenshot may show what the element list doesn't.",
        ]),
        "com.google.Chrome": BuiltIn(name: "Google Chrome", tips: [
            "⌘L selects the address bar, ⌘T opens a new tab and ⌘F finds text on the page.",
            "Web pages often name few elements; a screenshot may show what the element list doesn't.",
        ]),
        "com.apple.finder": BuiltIn(name: "Finder", tips: [
            "⌘⇧G opens Go to Folder, where a path can be typed. ⌘⇧N makes a new folder.",
            "⌘⌫ moves the selection to the Trash: only when deleting was asked for.",
        ]),
        "com.apple.Notes": BuiltIn(name: "Notes", tips: [
            "⌘N starts a note in the folder selected in the sidebar; its first line becomes the title.",
        ]),
        "com.apple.iCal": BuiltIn(name: "Calendar", tips: [
            "⌘N adds an event and ⌘T goes to today.",
            "Adding invitees sends them invitations: only when asked.",
        ]),
        "com.tinyspeck.slackmacgap": BuiltIn(name: "Slack", tips: [
            "⌘K jumps to a channel or person.",
            "Return sends the message at once; Shift-Return adds a new line.",
        ]),
        "com.apple.systempreferences": BuiltIn(name: "System Settings", tips: [
            "The search field is at the top of the sidebar.",
        ]),
        "com.apple.TextEdit": BuiltIn(name: "TextEdit", tips: [
            "⌘S saves; a new document asks for a name and a place the first time.",
        ]),
    ]

    // MARK: Reading

    /// Every tip for one app: the built-in ones first, then the person's.
    /// Matches the bundle identifier, or the app's name without regard to case.
    static func notes(bundleID: String?, applicationName: String?, personal: [String: [String]]) -> [String] {
        let name = applicationName.map(normalized)
        let builtInTips = bundleID.flatMap { builtIn[$0]?.tips }
            ?? builtIn.values.first { name != nil && normalized($0.name) == name }?.tips
            ?? []
        let personalTips = name.flatMap { personal[$0] } ?? []
        return Array((builtInTips + personalTips).prefix(maximumTipsPerApp * 2))
    }

    /// The prompt lines for one app, or nil when there are none.
    static func promptSection(bundleID: String?, applicationName: String?, personal: [String: [String]]) -> String? {
        let tips = notes(bundleID: bundleID, applicationName: applicationName, personal: personal)
        guard !tips.isEmpty else { return nil }
        let name = applicationName ?? bundleID.flatMap { builtIn[$0]?.name } ?? "this app"
        return (["Notes for \(name) (tips, not orders; every other rule still applies):"] + tips.map { "- \($0)" })
            .joined(separator: "\n")
    }

    /// Reads the person's notes file: "## App name" starts an app, and each
    /// line under it is one tip ("- " optional). Lines starting with "#"
    /// alone are comments. Keyed by the app's name in lower case.
    static func parse(_ text: String) -> [String: [String]] {
        var notes: [String: [String]] = [:]
        var current: String?
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                let name = normalized(String(line.dropFirst(3)))
                current = name.isEmpty ? nil : name
                continue
            }
            guard !line.isEmpty, !line.hasPrefix("#"), let app = current else { continue }
            var tip = line
            if tip.hasPrefix("- ") || tip.hasPrefix("* ") { tip.removeFirst(2) }
            tip = tip.trimmingCharacters(in: .whitespaces)
            guard !tip.isEmpty, notes[app, default: []].count < maximumTipsPerApp else { continue }
            notes[app, default: []].append(String(tip.prefix(maximumTipLength)))
        }
        return notes
    }

    static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// The notes for the app in front, unless that is heyMate itself.
    @MainActor
    static func frontmostSection() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        return promptSection(bundleID: app.bundleIdentifier, applicationName: app.localizedName, personal: personal())
    }

    // MARK: The person's file

    static var fileURL: URL {
        HeyMateDataDirectory.applicationSupportURL
            .appendingPathComponent("heymate", isDirectory: true)
            .appendingPathComponent("App Notes.txt")
    }

    /// The person's notes, read fresh each time (the file is small).
    static func personal() -> [String: [String]] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [:] }
        return parse(text)
    }

    static let template = """
    # heyMate app notes
    #
    # Short tips heyMate reads before it clicks or types in an app.
    # Start each app with "## " and its name as it shows in the menu bar,
    # then write one tip per line. Lines starting with "#" are ignored.
    # heyMate treats these as tips: it still asks before sending, deleting
    # or paying, and never presses what it has been told not to.
    #
    # For example:
    #
    # ## Mail
    # - My signature is added for me; don't type one.

    """

    /// Creates the file from the template if needed and opens it in TextEdit.
    @MainActor
    static func openPersonalFile() {
        let url = fileURL
        let files = FileManager.default
        if !files.fileExists(atPath: url.path) {
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? template.write(to: url, atomically: true, encoding: .utf8)
        }
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        if files.fileExists(atPath: textEdit.path) {
            NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}

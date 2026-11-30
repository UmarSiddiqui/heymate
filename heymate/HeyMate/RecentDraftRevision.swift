import ApplicationServices
import Foundation

/// Only a verified recent insertion can be revised, and only in the same
/// focused field with the same contents. This state lives in memory.
@MainActor
enum RecentDraftRevision {
    struct Draft {
        let id = UUID()
        let text: String
        let field: DraftFieldSnapshot
        let range: NSRange
        var previousText: String?
        let expires = ContinuousClock.now + .seconds(120)
    }

    private static var latest: Draft?

    static func record(_ text: String, replacing before: DraftFieldSnapshot?) {
        latest = nil
        guard let before, !text.isEmpty, text.utf16.count <= 10_000,
              let after = DictationInserter.focusedDraftField(),
              let range = before.verifiedReplacementRange(of: text, after: after) else { return }
        latest = Draft(text: text, field: after, range: range)
    }

    static func recent() -> Draft? {
        guard let latest, .now < latest.expires else {
            latest = nil
            return nil
        }
        return latest
    }

    static func canEdit(_ draft: Draft) -> Bool {
        guard recent()?.id == draft.id, let field = DictationInserter.focusedDraftField() else { return false }
        return draft.field.matches(field)
    }

    static func invalidate() { latest = nil }

    static func replace(id: UUID, with text: String) async throws {
        try await apply(id: id, text: text, keepUndo: true)
    }

    static func undo(id: UUID) async throws {
        guard let draft = recent(), draft.id == id, let previousText = draft.previousText else {
            throw ComputerUseError.protectedAction("There’s no recent draft revision to undo.")
        }
        guard !ComputerUseAction.looksLikeCredential(previousText) else { throw ComputerUseError.credentialEntryRefused }
        try await apply(id: id, text: previousText, keepUndo: false)
    }

    private static func apply(id: UUID, text: String, keepUndo: Bool) async throws {
        guard !Task.isCancelled, let draft = recent(), draft.id == id,
              !text.isEmpty, text.utf16.count <= 10_000,
              let field = DictationInserter.focusedDraftField(), draft.field.matches(field),
              isSettable(field.element, kAXSelectedTextRangeAttribute),
              setSelection(draft.range, on: field.element) else {
            throw ComputerUseError.protectedAction("The draft changed or the text field no longer supports safe editing.")
        }
        var selection: DraftFieldSnapshot?
        for attempt in 0..<6 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(25)) }
            guard !Task.isCancelled, latest?.id == id,
                  let selected = DictationInserter.focusedDraftField(), field.matches(selected) else { break }
            if selected.selection == draft.range { selection = selected; break }
        }
        guard let selected = selection else {
            restoreSelection(field, ifSelectionIs: draft.range)
            throw ComputerUseError.protectedAction("This app declined the draft edit.")
        }
        // Chromium can report AX write success without changing its editor.
        // Send web editors through their own paste handling after selection readback.
        let result = !field.isWebEditor && isSettable(field.element, kAXSelectedTextAttribute)
            ? AXUIElementSetAttributeValue(field.element, kAXSelectedTextAttribute as CFString, text as CFString)
            : .attributeUnsupported
        if result != .success {
            guard [.attributeUnsupported, .notImplemented, .illegalArgument].contains(result),
                  await DictationInserter.pasteIntoVerifiedDraftSelection(text, field: selected) else {
                restoreSelection(field, ifSelectionIs: draft.range)
                throw ComputerUseError.protectedAction("This app declined the draft edit.")
            }
        }
        try? await Task.sleep(for: .milliseconds(90))
        guard let after = DictationInserter.focusedDraftField(),
              let range = selected.verifiedReplacementRange(of: text, after: after) else {
            if latest?.id == id { latest = nil }
            throw ComputerUseError.protectedAction("The app accepted the edit, but its new text could not be verified.")
        }
        if latest?.id == id {
            latest = Draft(text: text, field: after, range: range, previousText: keepUndo ? draft.text : nil)
        }
    }

    private static func restoreSelection(_ original: DraftFieldSnapshot, ifSelectionIs selection: NSRange) {
        guard let current = DictationInserter.focusedDraftField(), original.matches(current),
              current.selection == selection else { return }
        _ = setSelection(original.selection, on: original.element)
    }

    private static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    private static func setSelection(_ range: NSRange, on element: AXUIElement) -> Bool {
        var span = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &span) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    nonisolated static func asksForRevision(_ request: String) -> Bool {
        let text = SpokenText.normalizedSpokenCommandText(SpokenText.normalizedCommandCandidate(from: request))
        if ["cut it in half", "cut this in half", "cut that in half", "cut the draft in half"].contains(text) { return true }
        let rewrite = #"^(?:please\s+)?(?:make|rewrite|revise|rephrase|shorten|polish|expand|simplify|tighten)\s+(?:it|that|this|what you (?:just )?typed|(?:the|this|that) (?:draft|text|reply))(?:\s+(?:a bit |much |slightly )?(?:shorter|longer|warmer|friendlier|clearer|simpler|more (?:concise|formal|casual|polite|professional|direct)))?$"#
        return text.range(of: rewrite, options: .regularExpression) != nil
    }

    nonisolated static func asksToUndo(_ request: String) -> Bool {
        let text = SpokenText.normalizedSpokenCommandText(SpokenText.normalizedCommandCandidate(from: request))
        return ["undo that draft edit", "undo the draft edit", "undo that draft revision", "undo the draft revision",
                "undo the last draft edit", "restore the previous draft"].contains(text)
    }

    nonisolated static func replacement(from response: String) -> String? {
        guard let text = try? JSONDecoder().decode(String.self, from: Data(response.utf8)),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf16.count <= 10_000,
              text.unicodeScalars.allSatisfy({ $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return text
    }
}

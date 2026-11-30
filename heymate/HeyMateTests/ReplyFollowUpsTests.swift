import ApplicationServices
import Foundation
import Testing
@testable import HeyMate

struct ReplyFollowUpsTests {
    @Test func followUpPreferenceCommandsAreExplicit() {
        #expect(ReplyFollowUps.spokenPreference("Please, turn off follow-up suggestions.") == false)
        #expect(ReplyFollowUps.spokenPreference("SHOW me the suggested follow-ups again please") == true)
        #expect(ReplyFollowUps.spokenPreference("Show next-step suggestions") == true)
        #expect(ReplyFollowUps.spokenPreference("Hide follow-ups") == false)
        #expect(ReplyFollowUps.spokenPreference("Explain how to hide follow-up questions") == nil)
        #expect(ReplyFollowUps.spokenPreference("Hide the follow-up questions and open Settings") == nil)
    }

    @Test func followUpPauseCountsOnlyDisplayedRowsPassedOver() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var state = ReplyFollowUps.Visibility()
        state.continued(after: UUID(), at: now)
        #expect(state.ignored == 0)
        for _ in 0..<7 {
            let message = UUID()
            state.presented(message, at: now)
            state.presented(message, at: now)
            state.continued(after: message, at: now)
            state.continued(after: message, at: now)
        }
        #expect(state.ignored == 7)
        #expect(!state.isPaused(at: now))
        let selected = UUID()
        state.presented(selected, at: now)
        state.engaged(with: selected)
        state.continued(after: selected, at: now)
        #expect(state.ignored == 0)

        for _ in 0..<8 {
            let message = UUID()
            state.presented(message, at: now)
            state.continued(after: message, at: now)
        }
        #expect(state.isPaused(at: now.addingTimeInterval(3599)))
        let hidden = UUID()
        state.presented(hidden, at: now)
        state.continued(after: hidden, at: now)
        #expect(state.ignored == 0)
        #expect(!state.isPaused(at: now.addingTimeInterval(3600)))
    }

    @Test func stripsMetadataAndKeepsOnlyUsableFollowUps() {
        let reply = ReplyFollowUps.split("""
            Click Export to save the file.

            <NEXT_ACTIONS>
            - Show me the export settings
            - /help
            - Show me the export settings
            - Compare PDF and SVG
            - Walk me through exporting
            - Explain transparency
            </NEXT_ACTIONS>
            """)
        #expect(reply.text == "Click Export to save the file.")
        #expect(reply.suggestions == ["Show me the export settings", "Compare PDF and SVG", "Walk me through exporting"])
    }

    @Test func partialMetadataNeverAppearsInLiveReply() {
        #expect(ReplyFollowUps.withoutStreamingBlock("An answer.\n<NEXT_AC") == "An answer.")
        #expect(ReplyFollowUps.withoutStreamingBlock("An answer.\n<-- keep this") == "An answer.\n<-- keep this")
        #expect(ReplyFollowUps.split("An answer.\n<NEXT_ACTIONS>\nA suggestion").text == "An answer.")
    }

    @Test func drawingFollowUpsPreserveKindAndRequestWithoutLeakingMetadata() {
        let reply = ReplyFollowUps.split("""
            A visual explanation.
            <NEXT_ACTIONS>
            ask | Show another example | Show a second example using the same diagram.
            task | Draft a checklist | Draft a checklist in chat based on the steps above.
            task | Duplicate | Draft a checklist in chat based on the steps above.
            open | Invalid | Open settings
            ask | Command | /help
            </NEXT_ACTIONS>
            """)
        #expect(reply.text == "A visual explanation.")
        #expect(reply.actions.map(\.kind) == [.ask, .task])
        #expect(reply.actions.map(\.label) == ["Show another example", "Draft a checklist"])
        #expect(reply.suggestions == ["Show a second example using the same diagram.", "Draft a checklist in chat based on the steps above."])
        #expect(ReplyFollowUps.withoutStreamingBlock("A visual explanation.\n<NEXT_ACTIONS>\ntask | Draft") == "A visual explanation.")
    }

    @Test func standaloneModelReplyKeepsModelAndScopedFollowUpsSeparate() throws {
        let reply = ReplyFollowUps.split("""
            Turn the model to see the knob.
            ```json
            {"model3d":{"title":"Fixture","parts":[{"name":"Knob","shape":"sphere","size":[0.5]}]}}
            ```
            <NEXT_ACTIONS>
            ask | Explain the knob | Explain what the knob does.
            task | Draft instructions | Draft inspection instructions in chat.
            </NEXT_ACTIONS>
            """)
        let extracted = Model3DParser.extract(from: reply.text)
        let model = try #require(extracted.model)
        #expect(model.parts.map(\.name) == ["Knob"])
        #expect(extracted.text.trimmingCharacters(in: .whitespacesAndNewlines) == "Turn the model to see the knob.")
        #expect(reply.actions.map(\.kind) == [.ask, .task])
        #expect(reply.actions.map(\.request) == ["Explain what the knob does.", "Draft inspection instructions in chat."])
    }

    @Test func savedChatKeepsScopedActionsAndReadsOlderQuestions() throws {
        let message = ChatMessage(id: UUID(), role: .assistant, text: "Answer.", createdAt: Date(),
                                  followUpSuggestions: ["Show more"])
        let old = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        #expect(old.followUpActions == [.init(kind: .ask, label: "Show more", request: "Show more")])
        var updated = message
        updated.replyFollowUps = [.init(kind: .task, label: "Prepare notes", request: "Prepare notes about the answer.")]
        let new = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(updated))
        #expect(new.followUpActions == updated.replyFollowUps)
    }

    @Test func draftRevisionAcceptsTextOnlyAndDoesNotTreatSendingAsEditing() {
        #expect(RecentDraftRevision.asksForRevision("Make it shorter."))
        #expect(RecentDraftRevision.asksForRevision("Please make what you just typed warmer"))
        #expect(RecentDraftRevision.asksForRevision("Cut this in half."))
        #expect(!RecentDraftRevision.asksForRevision("Make it shorter and send it"))
        #expect(RecentDraftRevision.asksToUndo("Undo that draft edit."))
        #expect(!RecentDraftRevision.asksToUndo("Undo that draft edit and send it"))
        #expect(!RecentDraftRevision.asksToUndo("Undo"))
        #expect(RecentDraftRevision.replacement(from: #""A shorter draft.""#) == "A shorter draft.")
        #expect(RecentDraftRevision.replacement(from: #"{"text":"Draft"}"#) == nil)
    }

    @MainActor @Test func draftVerificationRequiresTheExactReplacementInTheSameField() {
        let element = AXUIElementCreateApplication(1234)
        let old = "Hi 👋, before. Thanks!"
        let range = (old as NSString).range(of: "before")
        let before = DraftFieldSnapshot(element: element, process: 1234, value: old, selection: range, isWebEditor: true)
        let replacement = "new ✨ text"
        let expected = NSRange(location: range.location, length: replacement.utf16.count)
        let after = DraftFieldSnapshot(element: element, process: 1234, value: "Hi 👋, new ✨ text. Thanks!",
                                       selection: NSRange(location: NSMaxRange(expected), length: 0), isWebEditor: true)
        #expect(before.verifiedReplacementRange(of: replacement, after: after) == expected)

        let changed = DraftFieldSnapshot(element: element, process: 1234, value: "Hi 👋, new ✨ text. Goodbye!",
                                         selection: after.selection, isWebEditor: true)
        #expect(before.verifiedReplacementRange(of: replacement, after: changed) == nil)
        let other = DraftFieldSnapshot(element: AXUIElementCreateApplication(5678), process: 5678, value: after.value,
                                       selection: after.selection, isWebEditor: true)
        #expect(before.verifiedReplacementRange(of: replacement, after: other) == nil)
    }
}

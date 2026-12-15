import Foundation
import Testing
@testable import HeyMate

struct AgentReplyBlocksTests {
    @Test func stripsBlocksAndKeepsTheAnswer() {
        let text = """
        2 files and 1 folder.
        <RECAP>Counted the sample workspace.</RECAP>
        <TASK_TITLE>
        Sample count
        </TASK_TITLE>
        <SCREEN_CONTROL_REQUEST>
        Open the folder in Finder so you can see the two files.
        </SCREEN_CONTROL_REQUEST>
        """
        let blocks = AgentReplyBlocks.extract(from: text)
        #expect(blocks.spokenText == "2 files and 1 folder.")
        #expect(blocks.summary == "Counted the sample workspace.")
        #expect(blocks.presentedSummary == "Counted the sample workspace.")
        #expect(blocks.doneTitle == "Sample count")
        #expect(blocks.computerUseRequest == "Open the folder in Finder so you can see the two files.")
        #expect(blocks.routine == nil)
    }

    @Test func readsRepliesSavedWithTheEarlierBlockNames() {
        let saved = "Done.\n<SUMMARY>Old recap.</SUMMARY>\n<NEXT_ACTIONS>\ntask | Draft | Draft the reply\n</NEXT_ACTIONS>"
        let blocks = AgentReplyBlocks.extract(from: saved)
        #expect(blocks.spokenText == "Done.")
        #expect(blocks.summary == "Old recap.")
        #expect(blocks.nextActions == ["task | Draft | Draft the reply"])
    }

    @Test func capsSummaryAndNextActionsWhileKeepingTheRawText() {
        let summary = String(repeating: "a", count: 250)
        let longAction = "Open " + String(repeating: "b", count: 50)
        var lines = ["- \(longAction)"]
        lines.append(contentsOf: (1...5).map { "\($0). Step \($0)" })
        let text = """
        Answer.
        <RECAP>\(summary)</RECAP>
        <FOLLOW_UPS>
        \(lines.joined(separator: "\n"))
        </FOLLOW_UPS>
        """
        let blocks = AgentReplyBlocks.extract(from: text)
        #expect(blocks.summary == summary)
        #expect(blocks.presentedSummary?.count == AgentReplyBlocks.presentedSummaryLimit)
        #expect(blocks.nextActions.count == 6)
        #expect(blocks.nextActions[0] == longAction)
        #expect(blocks.presentedNextActions.count == 4)
        #expect(blocks.presentedNextActions[0] == String(longAction.prefix(AgentReplyBlocks.presentedNextActionCharacterLimit)))
        #expect(blocks.presentedNextActions.allSatisfy { $0.count <= AgentReplyBlocks.presentedNextActionCharacterLimit })
    }

    @Test func presentedArtifactsLeaveOutScratchPaths() {
        let text = """
        Wrote the report.
        <FILES>
        output/report.md
        tmp/notes.txt
        ./tmp/draft.md
        /tmp/outside.txt
        output/tmp/scratch.md
        TMP/again.txt
        https://example.test/post
        https://example.test/tmp/scratch
        </FILES>
        """
        let blocks = AgentReplyBlocks.extract(from: text)
        #expect(blocks.artifacts.count == 8)
        #expect(blocks.presentedArtifacts == ["output/report.md", "https://example.test/post"])
    }

    @Test func lastBlockWinsAndABrokenTagStaysInTheAnswer() {
        let text = """
        Keep <TASK_TITLE>unclosed
        <RECAP>First</RECAP>
        <RECAP>Second</RECAP>
        """
        let blocks = AgentReplyBlocks.extract(from: text)
        #expect(blocks.summary == "Second")
        #expect(blocks.spokenText.contains("unclosed"))
        #expect(!blocks.spokenText.contains("<RECAP>First</RECAP>"))
    }

    @Test func routineDecodesEachActionAndDropsBadJSON() {
        let created = AgentReplyBlocks.extract(from: """
        Done counting.
        <SCHEDULE>{"action":"create","interval_minutes":30,"title":"Digest","task":"Count the inbox"}</SCHEDULE>
        """)
        #expect(created.spokenText == "Done counting.")
        guard case .create(let every, let title, let task) = created.routine?.declaration else {
            Issue.record("Expected a create declaration")
            return
        }
        #expect(every == 30)
        #expect(title == "Digest")
        #expect(task == "Count the inbox")

        // Saved replies may still use the earlier interval and rename keys.
        let updated = AgentReplyBlocks.extract(from: """
        <SCHEDULE>
        ```json
        {"action":"update","every_minutes":15,"title":"Digest","task":"Count unread","new_title":"Morning digest"}
        ```
        </SCHEDULE>
        """)
        guard case .update(let minutes, let oldTitle, let task, let newTitle) = updated.routine?.declaration else {
            Issue.record("Expected an update declaration")
            return
        }
        #expect(minutes == 15)
        #expect(oldTitle == "Digest")
        #expect(task == "Count unread")
        #expect(newTitle == "Morning digest")

        for sample in [
            (#"{"action":"pause","title":"Digest"}"#, "pause"),
            (#"{"action":"resume","title":"Digest"}"#, "resume"),
            (#"{"action":"delete","title":"Digest"}"#, "delete")
        ] {
            let blocks = AgentReplyBlocks.extract(from: "<SCHEDULE>\(sample.0)</SCHEDULE>")
            switch blocks.routine?.declaration {
            case .pause(let title):
                #expect(sample.1 == "pause")
                #expect(title == "Digest")
            case .resume(let title):
                #expect(sample.1 == "resume")
                #expect(title == "Digest")
            case .delete(let title):
                #expect(sample.1 == "delete")
                #expect(title == "Digest")
            case .create(_, _, _), .update(_, _, _, _), nil:
                Issue.record("Expected \(sample.1)")
            }
        }

        let broken = AgentReplyBlocks.extract(from: """
        Still the answer.
        <SCHEDULE>{"action":"archive"}</SCHEDULE>
        """)
        #expect(broken.spokenText == "Still the answer.")
        #expect(broken.routine == nil)
    }

    @Test func summaryRedactionStillRemovesASyntheticToken() {
        let token = "ghp_" + String(repeating: "x", count: 30)
        let text = MateRunReport.finished(
            summary: "Long answer.\n<RECAP>Counted 2 files. \(token)</RECAP>",
            changedFileCount: 0
        )
        #expect(text.hasPrefix("Result\n\nCounted 2 files."))
        #expect(!text.contains(token))
        #expect(!text.contains("Long answer"))
    }
}

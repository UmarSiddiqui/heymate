import Foundation
import Testing
@testable import HeyMate

struct WorkDoneDropTests {
    @Test func findsTheFirstExistingDocumentTheReplyNames() {
        let reply = """
        Done. The brief is in [launch.md](file:///Users/me/Mates/launch%20brief.md), and notes in /Users/me/Mates/notes.txt.
        Also see /Users/me/missing.pdf.
        """
        let found = WorkDoneDocument.find(in: reply) { $0 == "/Users/me/Mates/launch brief.md" }
        #expect(found?.path == "/Users/me/Mates/launch brief.md")
        #expect(WorkDoneDocument.find(in: reply) { _ in false } == nil)
        #expect(WorkDoneDocument.find(in: "Saved to /Users/me/app.swift") { _ in true } == nil)
    }

    @Test func summaryIsTheFirstPlainLineTrimmed() {
        #expect(WorkDoneDocument.summary("# Report\n\n**The site** failed on DNS.\nMore") == "The site failed on DNS.")
        #expect(WorkDoneDocument.summary(String(repeating: "a", count: 200)).count == 96)
    }
}

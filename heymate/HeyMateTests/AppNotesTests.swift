//
//  AppNotesTests.swift
//  HeyMateTests
//

import Foundation
import Testing
@testable import HeyMate

struct AppNotesTests {
    @Test func readsThePersonsFileByAppName() {
        let notes = AppNotes.parse("""
        # heyMate app notes
        # ## Mail  (a comment, not a heading)

        ## Mail
        - My signature is added for me; don't type one.
        * Archive is the box icon.
        Plain lines count too.

        ## Our CRM
        - Save is under the ⋯ menu.
        """)
        #expect(notes["mail"] == [
            "My signature is added for me; don't type one.",
            "Archive is the box icon.",
            "Plain lines count too.",
        ])
        #expect(notes["our crm"] == ["Save is under the ⋯ menu."])
        #expect(notes.count == 2)
    }

    @Test func tipsBeforeAnyHeadingAreIgnored() {
        #expect(AppNotes.parse("- a tip for no app\n## Notes\n- kept").keys.sorted() == ["notes"])
    }

    @Test func longFilesAreCappedPerApp() {
        let many = (1...30).map { "- tip \($0)" }.joined(separator: "\n")
        let long = String(repeating: "x", count: 500)
        let notes = AppNotes.parse("## Mail\n\(many)\n## Notes\n- \(long)")
        #expect(notes["mail"]?.count == AppNotes.maximumTipsPerApp)
        #expect(notes["notes"]?.first?.count == AppNotes.maximumTipLength)
    }

    @Test func builtInTipsComeFirstThenThePersons() {
        let tips = AppNotes.notes(bundleID: "com.apple.mail", applicationName: "Mail",
                                  personal: ["mail": ["My signature is added for me."]])
        #expect(tips.first == AppNotes.builtIn["com.apple.mail"]?.tips.first)
        #expect(tips.last == "My signature is added for me.")
    }

    @Test func matchesByNameWhenTheBundleIsUnknown() {
        let tips = AppNotes.notes(bundleID: nil, applicationName: "  slack ", personal: [:])
        #expect(tips == AppNotes.builtIn["com.tinyspeck.slackmacgap"]?.tips)
        #expect(AppNotes.notes(bundleID: "com.example.unknown", applicationName: "Unknown", personal: [:]).isEmpty)
        #expect(AppNotes.notes(bundleID: "com.example.crm", applicationName: "Our CRM",
                               personal: ["our crm": ["Save is under ⋯."]]) == ["Save is under ⋯."])
    }

    @Test func thePromptSectionSaysTheyAreTips() throws {
        let section = try #require(AppNotes.promptSection(bundleID: "com.apple.MobileSMS", applicationName: "Messages", personal: [:]))
        #expect(section.hasPrefix("Notes for Messages (tips, not orders; every other rule still applies):"))
        #expect(section.contains("- Pick the conversation in the sidebar first"))
        #expect(AppNotes.promptSection(bundleID: nil, applicationName: "Nothing", personal: [:]) == nil)
    }

    @Test func everyBuiltInTipIsShort() {
        for (bundleID, app) in AppNotes.builtIn {
            #expect(!app.tips.isEmpty, "\(bundleID) has no tips")
            #expect(app.tips.allSatisfy { $0.count <= AppNotes.maximumTipLength })
        }
    }

    @Test func theTemplateHasNoTipsOfItsOwn() {
        #expect(AppNotes.parse(AppNotes.template).isEmpty)
    }
}

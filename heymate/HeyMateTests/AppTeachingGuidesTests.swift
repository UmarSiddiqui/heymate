import Foundation
import Testing
@testable import HeyMate

struct AppTeachingGuidesTests {
    @Test func onlyTheRequestedWorkflowIsIncluded() throws {
        let scenarios: [(String, AppTeachingGuides.App, String)] = [
            ("How do I crop this?", .photopea, "Crop the canvas"),
            ("How do I mask part of a layer?", .photopea, "Hide part of a layer with a mask"),
            ("How do I export a PNG?", .photopea, "Export a PNG or JPG"),
            ("How do I freeze the first row?", .googleSheets, "Freeze rows or columns"),
            ("Where is Create filter view?", .googleSheets, "Create a filter view"),
            ("Walk me through creating a pivot table", .googleSheets, "Create a pivot table"),
            ("Where is Slide Layout?", .keynote, "Apply a slide layout"),
            ("Show me how to animate an object", .keynote, "Animate an object onto a slide"),
            ("How do I export this as a PDF?", .keynote, "Export slides as a PDF"),
            ("Where are the thumbnails?", .preview, "Jump to a PDF page"),
            ("Show me how to highlight text", .preview, "Add a PDF annotation"),
            ("Walk me through signing a PDF", .preview, "Place your own signature in a PDF"),
            ("How do I replace this word?", .textEdit, "Find and replace text"),
            ("Show me how to convert this to plain text", .textEdit, "Convert a document to plain text"),
            ("How do I export this document as a PDF?", .textEdit, "Export a TextEdit document as a PDF"),
            ("Where is the path bar?", .finder, "Show the path bar"),
            ("How do I check this file size?", .finder, "Get information about a file or folder"),
            ("Where is Go to Folder?", .finder, "Go to a folder by its path"),
            ("How do I freeze the header row?", .numbers, "Freeze header rows or columns"),
            ("Show me how to sort this table", .numbers, "Sort a table by a column"),
            ("Where is Quick Filter?", .numbers, "Filter a table by column values"),
            ("How do I add page numbers?", .pages, "Add page numbers"),
            ("Where is the word count?", .pages, "Show word count and other statistics"),
            ("How do I export a PDF?", .pages, "Export a Pages document as a PDF"),
        ]
        for (request, app, title) in scenarios {
            let prompt = try #require(AppTeachingGuides.prompt(for: request, appOnScreen: app))
            #expect(prompt.contains(title))
            #expect(prompt.contains("Check that"))
            #expect(prompt.components(separatedBy: "Reference:").count == 2)
            #expect(prompt.contains("Use visible evidence"))
        }
    }

    @Test func onlySupportedEditorPagesMatchTheBrowser() throws {
        func match(_ address: String) throws -> AppTeachingGuides.App? {
            AppTeachingGuides.appOnScreen(bundleID: "com.google.Chrome", page: try #require(URL(string: address)))
        }
        #expect(try match("https://www.photopea.com/") == .photopea)
        #expect(try match("https://photopea.com/#example") == .photopea)
        #expect(try match("https://www.photopea.com/learn/masks") == nil)
        #expect(try match("https://photopea.com.example.com/") == nil)
        #expect(try match("https://docs.google.com/spreadsheets/d/example-id_2/edit#gid=3") == .googleSheets)
        #expect(try match("https://docs.google.com/spreadsheets/u/1/d/example-id_2/edit?usp=sharing") == .googleSheets)
        for page in [
            "http://docs.google.com/spreadsheets/d/example/edit",
            "https://docs.google.com:8080/spreadsheets/d/example/edit",
            "https://docs.google.com/spreadsheets/u/0/",
            "https://docs.google.com/spreadsheets/d/example/copy",
            "https://docs.google.com/spreadsheets/d/e/example/pubhtml",
            "https://docs.google.com/spreadsheets/d/example/edit%0A",
            "https://docs.google.com/document/d/example/edit",
            "https://docs.google.com.example.com/spreadsheets/d/example/edit",
        ] {
            #expect(try match(page) == nil)
        }
        #expect(AppTeachingGuides.appOnScreen(bundleID: "com.apple.iWork.Keynote", page: nil) == .keynote)
        #expect(AppTeachingGuides.appOnScreen(bundleID: "com.apple.Preview", page: nil) == .preview)
        #expect(AppTeachingGuides.appOnScreen(bundleID: "com.apple.TextEdit", page: nil) == .textEdit)
        #expect(AppTeachingGuides.appOnScreen(bundleID: "com.apple.finder", page: nil) == .finder)
        #expect(AppTeachingGuides.appOnScreen(bundleID: "com.apple.iWork.Numbers", page: nil) == .numbers)
        #expect(AppTeachingGuides.appOnScreen(bundleID: "com.apple.iWork.Pages", page: nil) == .pages)
    }

    @Test func explicitlyNamingAnOffscreenAppKeepsGuidanceTextOnly() throws {
        let prompt = try #require(AppTeachingGuides.prompt(for: "Can you show me how to add a mask in Photopea?", appOnScreen: .keynote))
        #expect(prompt.contains("Photopea"))
        #expect(prompt.contains("Give written directions"))
        #expect(prompt.contains("omit cursor targets"))
        #expect(AppTeachingGuides.prompt(for: "Export a PNG from Photopea", appOnScreen: .photopea) == nil)
        #expect(AppTeachingGuides.prompt(for: "How do I preview my presentation?", appOnScreen: nil) == nil)
        #expect(AppTeachingGuides.prompt(for: "How do I export from Keynote and Photopea?", appOnScreen: .keynote) == nil)
        #expect(AppTeachingGuides.prompt(for: "How do I find and replace in TextEdit?", appOnScreen: .preview)?.contains("omit cursor targets") == true)
        #expect(AppTeachingGuides.prompt(for: "How do I do a text edit?", appOnScreen: nil) == nil)
        #expect(AppTeachingGuides.prompt(for: "How do I freeze rows in Google Sheets?", appOnScreen: nil)?.contains("omit cursor targets") == true)
        #expect(AppTeachingGuides.prompt(for: "How do I sort these sheets?", appOnScreen: nil) == nil)
        #expect(AppTeachingGuides.prompt(for: "How do I sort these numbers?", appOnScreen: nil) == nil)
        #expect(AppTeachingGuides.prompt(for: "How do I sort in Numbers?", appOnScreen: .finder)?.contains("omit cursor targets") == true)
        #expect(AppTeachingGuides.prompt(for: "How do I filter in apple numbers?", appOnScreen: .numbers)?.contains("Use visible evidence") == true)
        #expect(AppTeachingGuides.prompt(for: "Where is the path bar in Finder?", appOnScreen: .numbers)?.contains("omit cursor targets") == true)
        #expect(AppTeachingGuides.prompt(for: "How do I add page numbers in Pages?", appOnScreen: .preview)?.contains("omit cursor targets") == true)
        #expect(AppTeachingGuides.prompt(for: "How do I find the word count in Apple Pages?", appOnScreen: .pages)?.contains("Use visible evidence") == true)
        #expect(AppTeachingGuides.prompt(for: "How do I number these pages?", appOnScreen: nil) == nil)
    }

    @Test func browserGuidanceRequiresTheSameEditorAtEveryStage() throws {
        let editor = try #require(URL(string: "https://www.photopea.com/#first"))
        let otherDocument = try #require(URL(string: "https://www.photopea.com/#second"))
        let tutorial = try #require(URL(string: "https://www.photopea.com/learn/masks"))
        #expect(AppTeachingGuides.verifiedBrowserApp(startPage: editor, capturedPage: editor, focusedPage: editor) == .photopea)
        #expect(AppTeachingGuides.verifiedBrowserApp(startPage: editor, capturedPage: tutorial, focusedPage: editor) == nil)
        #expect(AppTeachingGuides.verifiedBrowserApp(startPage: editor, capturedPage: editor, focusedPage: otherDocument) == nil)
        #expect(AppTeachingGuides.verifiedBrowserApp(startPage: editor, capturedPage: nil, focusedPage: editor) == nil)
        #expect(AppTeachingGuides.verifiedBrowserApp(startPage: tutorial, capturedPage: tutorial, focusedPage: tutorial) == nil)

        let sheet = try #require(URL(string: "https://docs.google.com/spreadsheets/d/example/edit#gid=0"))
        let otherSheetTab = try #require(URL(string: "https://docs.google.com/spreadsheets/d/example/edit#gid=1"))
        let otherFile = try #require(URL(string: "https://docs.google.com/spreadsheets/d/other/edit#gid=0"))
        #expect(AppTeachingGuides.verifiedBrowserApp(startPage: sheet, capturedPage: sheet, focusedPage: sheet) == .googleSheets)
        #expect(AppTeachingGuides.verifiedBrowserApp(startPage: sheet, capturedPage: sheet, focusedPage: otherSheetTab) == nil)
        #expect(AppTeachingGuides.verifiedBrowserApp(startPage: sheet, capturedPage: otherFile, focusedPage: sheet) == nil)
    }
}

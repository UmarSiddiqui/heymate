import Foundation

/// Screen teaching uses app UI landmarks. Connector guides continue to describe API calls.
nonisolated enum AppTeachingGuides {
    enum App: CaseIterable, Hashable, Sendable {
        case photopea, googleSheets, keynote, preview, textEdit, finder, numbers, pages

        var name: String {
            switch self {
            case .photopea: "Photopea"
            case .googleSheets: "Google Sheets"
            case .keynote: "Keynote for Mac"
            case .preview: "Preview for Mac"
            case .textEdit: "TextEdit for Mac"
            case .finder: "Finder for Mac"
            case .numbers: "Numbers for Mac"
            case .pages: "Pages for Mac"
            }
        }
    }

    struct Step: Sendable {
        let action: String
        let expected: String

        init(_ action: String, _ expected: String) {
            self.action = action
            self.expected = expected
        }
    }

    struct Workflow: Sendable {
        let title: String
        let cues: [String]
        let steps: [Step]
        let source: String

        init(_ title: String, cues: [String], _ steps: [Step], source: String) {
            self.title = title
            self.cues = cues
            self.steps = steps
            self.source = source
        }
    }

    static func namesInRequest(_ request: String) -> [App] {
        let patterns: [(App, String)] = [
            (.photopea, #"\bphotopea\b"#),
            (.googleSheets, #"\bgoogle\s+sheets\b"#),
            (.keynote, #"\bkeynote\b"#),
            (.preview, #"\b(?:(?:in|using|with|apple)\s+preview|preview\s+(?:app|on (?:my )?(?:the )?mac))\b"#),
            (.textEdit, #"\btextedit\b"#),
            (.finder, #"\bfinder\b"#),
            (.numbers, #"\b(?:apple\s+numbers|numbers\s+(?:app|for\s+mac|on\s+(?:my\s+)?mac)|(?-i:Numbers))\b"#),
            (.pages, #"\b(?:apple\s+pages|pages\s+(?:app|for\s+mac)|(?:in|with|using|from)\s+(?-i:Pages))\b"#),
        ]
        return patterns.compactMap { app, pattern in
            request.range(of: pattern, options: [.caseInsensitive, .regularExpression]) == nil ? nil : app
        }
    }

    static func appOnScreen(bundleID: String?, page: URL?) -> App? {
        switch bundleID {
        case "com.apple.iWork.Keynote": return .keynote
        case "com.apple.Preview": return .preview
        case "com.apple.TextEdit": return .textEdit
        case "com.apple.finder": return .finder
        case "com.apple.iWork.Numbers": return .numbers
        case "com.apple.iWork.Pages": return .pages
        default: break
        }
        guard let page, page.scheme?.lowercased() == "https", let host = page.host?.lowercased(),
              page.user == nil, page.password == nil, page.port == nil || page.port == 443 else { return nil }
        switch host {
        case "photopea.com", "www.photopea.com":
            return page.path.isEmpty || page.path == "/" ? .photopea : nil
        case "docs.google.com":
            let editorPath = #"\A/spreadsheets/(?:u/[0-9]+/)?d/[A-Za-z0-9_-]+/edit/?\z"#
            let path = URLComponents(url: page, resolvingAgainstBaseURL: false)?.percentEncodedPath
            return path?.range(of: editorPath, options: .regularExpression) == nil ? nil : .googleSheets
        default:
            return nil
        }
    }

    static func verifiedBrowserApp(startPage: URL?, capturedPage: URL?, focusedPage: URL?) -> App? {
        guard let startPage, startPage == capturedPage, startPage == focusedPage else { return nil }
        return appOnScreen(bundleID: nil, page: startPage)
    }

    static func prompt(for request: String, appOnScreen current: App?) -> String? {
        guard TalkContextPolicy.asksForGuidance(request) else { return nil }
        let named = namesInRequest(request)
        guard named.count <= 1, let app = named.first ?? current, let available = workflows[app] else { return nil }
        let text = request.lowercased()
        let scored = available.map { workflow in
            let score = workflow.cues.filter { cue in
                text.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: cue) + #"\b"#, options: .regularExpression) != nil
            }.count
            return (workflow, score)
        }
        let best = scored.map(\.1).max() ?? 0
        let matches = best > 0 ? scored.filter { $0.1 == best }.map(\.0) : available
        let guidance = current == app
            ? "Use visible evidence before pointing at a control. If a target is missing, ask what the person sees."
            : "Give written directions. The target app is unverified on screen, so omit cursor targets and visual actions for this guide."
        let steps = matches.map { workflow in
            let numbered = workflow.steps.enumerated().map { index, step in
                "\(index + 1). \(step.action) Check that \(step.expected)"
            }.joined(separator: "\n")
            return "\(workflow.title)\n\(numbered)\nReference: \(workflow.source)"
        }.joined(separator: "\n\n")
        return "App teaching guide for \(app.name). Teach the requested workflow. During a walkthrough, give one action and its visible check at a time. \(guidance)\n\n\(steps)"
    }

    static let workflows: [App: [Workflow]] = [
        .photopea: [
            Workflow("Crop the canvas", cues: ["crop", "crop tool"], [
                .init("Pick Crop in the left toolbar.", "the crop controls appear above the canvas."),
                .init("Drag out the crop and adjust its border handles.", "the retained area is inside the crop border."),
                .init("Use the confirm control in the tool options or press Return.", "the canvas matches the chosen bounds."),
            ], source: "https://www.photopea.com/learn/image-size"),
            Workflow("Hide part of a layer with a mask", cues: ["mask", "hide part", "raster mask"], [
                .init("Select the layer in Layers and add a raster mask.", "a second thumbnail appears on that layer."),
                .init("Click the mask thumbnail and choose Brush with black as the foreground color.", "the mask thumbnail has focus."),
                .init("Paint where that layer should disappear. Use white to restore areas.", "the image pixels remain in the layer and visibility follows the mask."),
            ], source: "https://www.photopea.com/learn/masks"),
            Workflow("Export a PNG or JPG", cues: ["export", "png", "jpg", "jpeg", "download"], [
                .init("Use Photopea’s File menu, then Export As, and choose PNG or JPG. Choose PNG if transparency is needed.", "the export dialog shows the chosen format."),
                .init("Check the preview and dimensions. Adjust quality for JPG if needed.", "the settings match the intended output."),
                .init("Click Save in the export dialog and check the browser’s downloads.", "the exported file has the expected extension."),
            ], source: "https://www.photopea.com/learn/opening-saving"),
        ],
        .googleSheets: [
            Workflow("Freeze rows or columns", cues: ["freeze", "frozen", "pin the header"], [
                .init("Select the last row or column you want to keep visible.", "its header is selected."),
                .init("Open View > Freeze and choose the number of rows or columns to keep.", "a divider marks the frozen area."),
                .init("Scroll the sheet.", "the frozen rows or columns stay in view."),
            ], source: "https://support.google.com/docs/answer/9060449"),
            Workflow("Create a filter view", cues: ["filter", "filter view"], [
                .init("Open Data > Create filter view.", "the sheet enters a filter view."),
                .init("Open a column’s filter menu and choose which values or conditions to show.", "the view hides rows that do not match."),
                .init("If you want to use the view again and have edit access, click Save View and give it a name.", "the named view can be reopened from Data > Change view."),
            ], source: "https://support.google.com/docs/answer/3540681"),
            Workflow("Create a pivot table", cues: ["pivot", "pivot table"], [
                .init("Select the source cells, including a header for every column.", "the selection covers the data to summarize."),
                .init("Choose Insert > Pivot table and confirm where to place it.", "the pivot table editor opens beside the sheet."),
                .init("Add a grouping field under Rows or Columns and a measure under Values. Choose the summary calculation you need.", "the resulting table shows the expected groups and totals."),
            ], source: "https://support.google.com/docs/answer/1272900"),
        ],
        .keynote: [
            Workflow("Apply a slide layout", cues: ["layout", "placeholder", "slide layout"], [
                .init("Select the slide thumbnail in the navigator.", "the thumbnail is selected and the sidebar shows slide controls."),
                .init("Open Format, then Slide Layout.", "layout choices for the current theme are shown."),
                .init("Select the layout you want.", "that slide shows the new placeholder arrangement."),
            ], source: "https://support.apple.com/en-ie/119885"),
            Workflow("Animate an object onto a slide", cues: ["animate", "animation", "build in", "appear"], [
                .init("Select the object on the slide and open Animate.", "the sidebar shows object animation controls."),
                .init("Choose Build In, then Add an Effect and pick an effect.", "the selected object shows the build effect in the sidebar."),
                .init("Preview the effect.", "the object enters in the chosen style."),
            ], source: "https://support.apple.com/en-is/guide/keynote/tan72234bb6/mac"),
            Workflow("Export slides as a PDF", cues: ["pdf", "export"], [
                .init("In the presentation, choose File, Export To, then PDF.", "PDF export options appear."),
                .init("Review the page options and image quality, then proceed to the save location.", "the save dialog is ready for a PDF filename."),
                .init("Save and open the PDF.", "the exported slides and any selected inclusions are present."),
            ], source: "https://support.apple.com/en-om/guide/keynote/tana0d19882a/mac"),
        ],
        .preview: [
            Workflow("Jump to a PDF page", cues: ["page", "thumbnail", "thumbnails", "sidebar"], [
                .init("In Preview’s View menu, choose Thumbnails.", "page thumbnails appear in the sidebar."),
                .init("Select the intended thumbnail, or use Go to Page from the Go menu.", "the main view shows the selected page."),
            ], source: "https://support.apple.com/en-md/guide/preview/prvw11470/mac"),
            Workflow("Add a PDF annotation", cues: ["annotate", "annotation", "markup", "highlight", "note"], [
                .init("Open the Markup toolbar in the PDF document.", "annotation controls appear above the page."),
                .init("Choose the appropriate tool, such as a text box or a highlight for selected text.", "the annotation appears on the intended page."),
                .init("Use File > Save to preserve editable annotations.", "the annotation is still present when the PDF is reopened."),
            ], source: "https://support.apple.com/en-afri/guide/preview/prvw11580/mac"),
            Workflow("Place your own signature in a PDF", cues: ["sign", "signing", "signature"], [
                .init("Open the Markup toolbar and find Sign.", "the Sign menu offers existing signatures or a way to create one."),
                .init("Choose or create your signature yourself.", "a signature annotation appears on the page."),
                .init("Move and size the annotation where intended, then review it before saving.", "it appears at the intended position and size."),
            ], source: "https://support.apple.com/en-ie/guide/preview/prvw35725/mac"),
        ],
        .textEdit: [
            Workflow("Find and replace text", cues: ["find", "replace", "search"], [
                .init("Choose Edit > Find > Find, then enter the text to find.", "the Find bar identifies the matches."),
                .init("Select the Replace checkbox beside Done and enter the replacement.", "a second field shows the replacement text."),
                .init("Choose Replace for the current match, or All if every match should change.", "the intended text changed in the document."),
                .init("Click Done when the changes look right.", "the Find bar closes and the edited document stays open."),
            ], source: "https://support.apple.com/guide/textedit/find-and-replace-text-txtef6cfde1a/mac"),
            Workflow("Convert a document to plain text", cues: ["plain text", "make plain text", "remove formatting", "txt"], [
                .init("If you need the original formatting, hold Option and choose File > Save As to make a copy first.", "the copy is open before you convert it."),
                .init("Choose Format > Make Plain Text and review any conversion prompt.", "the document shows its text without rich formatting."),
                .init("Save the plain text document.", "the saved file opens as plain text with the expected contents."),
            ], source: "https://support.apple.com/guide/textedit/txtee6663a0e/mac"),
            Workflow("Export a TextEdit document as a PDF", cues: ["export", "pdf", "export as pdf"], [
                .init("Choose File > Export as PDF.", "a save sheet opens for the PDF."),
                .init("Choose a destination, review the name, and save the PDF.", "a PDF appears at the destination."),
                .init("Open the exported PDF and check its pages.", "the text is readable and the original document remains open in TextEdit."),
            ], source: "https://support.apple.com/guide/textedit/txtee6663a0e/mac"),
        ],
        .finder: [
            Workflow("Show the path bar", cues: ["path bar", "breadcrumbs", "folder path"], [
                .init("With a Finder window open, choose View > Show Path Bar. If the menu says Hide Path Bar, leave it on.", "the bottom of the window shows the folders leading to the current location."),
                .init("For a selected file, check the path bar to see its enclosing folders.", "the displayed path belongs to the selected item."),
            ], source: "https://support.apple.com/en-mt/guide/mac-help/mchlp1774/mac"),
            Workflow("Get information about a file or folder", cues: ["get info", "file info", "file size", "file information"], [
                .init("Select the intended item in Finder.", "only that item is selected."),
                .init("Use File > Get Info or press Command-I.", "the information window names the selected file or folder."),
                .init("Look under General for details such as size and location.", "the details match the item named at the top."),
            ], source: "https://support.apple.com/en-mt/guide/mac-help/mchlp1774/mac"),
            Workflow("Go to a folder by its path", cues: ["go to folder", "pathname", "open a path"], [
                .init("In Finder, choose Go > Go to Folder.", "a field appears for entering a folder path."),
                .init("Enter or paste the path you want, then select the matching destination and press Return.", "the Finder window opens at the intended folder."),
            ], source: "https://support.apple.com/en-gb/guide/mac-help/-mchlp1236/mac"),
        ],
        .pages: [
            Workflow("Add page numbers", cues: ["page number", "page numbers", "number the pages", "footer", "header"], [
                .init("Hover over the top or bottom of the page and click the header or footer field you want. If the fields are off, enable Header or Footer in the Document sidebar.", "the intended field has the text cursor."),
                .init("Click Insert Page Number and choose a style. If the pop-up is absent, use Insert in the toolbar and choose Page Number.", "the selected field displays the current page number."),
                .init("Check another page in the same section.", "its number changes to match its position."),
            ], source: "https://support.apple.com/guide/pages/tan5387422b5/mac"),
            Workflow("Show word count and other statistics", cues: ["word count", "count words", "character count", "paragraph count", "page count"], [
                .init("Open View in the toolbar and choose Show Word Count, or Show followed by the last statistic used.", "a counter appears at the bottom of the document."),
                .init("Open the counter’s menu and choose the statistic you need.", "the counter displays the chosen statistic."),
                .init("To count part of the document, select that text.", "the count updates to reflect the selection."),
            ], source: "https://support.apple.com/guide/pages/tand47165437/mac"),
            Workflow("Export a Pages document as a PDF", cues: ["export", "pdf", "export as pdf"], [
                .init("Choose File > Export To > PDF.", "Pages shows PDF export options."),
                .init("Review the options, then choose a filename and destination and export.", "a PDF copy appears at the selected destination."),
                .init("Open the PDF and review it.", "the expected pages and content are present."),
            ], source: "https://support.apple.com/guide/pages/tance1161f26/mac"),
        ],
        .numbers: [
            Workflow("Freeze header rows or columns", cues: ["freeze", "frozen", "pin the header"], [
                .init("Select the table and open the Table tab in the Format sidebar.", "the Headers & Footer controls belong to the selected table."),
                .init("If needed, set how many header rows or columns the table should have. Then use the corresponding menu to choose Freeze Header Rows or Freeze Header Columns.", "the chosen freeze option is checked."),
                .init("Scroll past the header.", "the frozen header stays visible."),
            ], source: "https://support.apple.com/en-ae/guide/numbers/tan504013a74/mac"),
            Workflow("Sort a table by a column", cues: ["sort", "alphabetize", "alphabetise", "ascending", "descending"], [
                .init("Select the table and hover over the letter of the column to sort by.", "an arrow is visible beside the column letter."),
                .init("Open the arrow menu and choose Sort Ascending or Sort Descending.", "the body rows follow the chosen order and each row's values stay together."),
            ], source: "https://support.apple.com/en-ke/guide/numbers/tanb46cee2b1/mac"),
            Workflow("Filter a table by column values", cues: ["filter", "quick filter", "hide rows by value"], [
                .init("Select a cell or column. Open the arrow menu beside the column letter and choose Quick Filter.", "the menu lists values from the selected column."),
                .init("Select the values to show, then click elsewhere on the sheet.", "the table shows the matching rows."),
                .init("Review or turn off the filter in the Filter tab of the Organize sidebar.", "the sidebar shows the rule for that table."),
            ], source: "https://support.apple.com/en-by/guide/numbers/tan28bd63a8a/mac"),
        ],
    ]
}

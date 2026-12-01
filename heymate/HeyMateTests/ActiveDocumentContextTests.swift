import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import HeyMate

struct ActiveDocumentContextTests {
    @Test func explicitPhysicalPages() {
        #expect(ActiveDocumentContext.requestedPages(in: "Explain page 12 of this PDF") == 12...12)
        #expect(ActiveDocumentContext.requestedPages(in: "Summarize pages 4–7") == 4...7)
        #expect(ActiveDocumentContext.requestedPages(in: "Read pages 7 through 4") == nil)
        #expect(ActiveDocumentContext.requestedPages(in: "Summarize this document from 2026") == nil)
    }

    @Test func readingMoreRequiresAnExplicitDocumentRequest() {
        #expect(ActiveDocumentContext.asksToContinue("Read the next section of this document."))
        #expect(ActiveDocumentContext.asksToContinue("Please summarize the rest of the same PDF"))
        #expect(!ActiveDocumentContext.asksToContinue("Open the next page"))
        #expect(!ActiveDocumentContext.asksToContinue("Read more of this document and email it"))
    }

    @Test func readsBelowTheFoldWithPageLabelsAndCoverage() throws {
        let pdf = try makePDF(pageCount: 12)
        var nextPage: Int?
        let result = try #require(ActiveDocumentContext.pdfExcerpt(pdf, title: "QA fixture.pdf", pages: 10...11) { page, offset in
            #expect(offset == 0)
            nextPage = page
            return nil
        })
        #expect(result.coverage.firstPage == 10)
        #expect(result.coverage.lastPage == 11)
        #expect(result.coverage.totalPages == 12)
        #expect(result.coverage.characters == result.text.count)
        #expect(result.text.contains("[PDF page 10]\nDocument fixture marker 10"))
        #expect(!result.text.contains("[PDF page 9]"))
        #expect(result.prompt?.contains("Pages 10–11 of 12") == true)
        #expect(nextPage == 12)
    }

    @Test func batchesCoverTheSamePDFInOrder() throws {
        let pdf = try makePDF(pageCount: 12)
        var nextPage: Int?
        let first = try #require(ActiveDocumentContext.pdfExcerpt(pdf, title: "Fixture.pdf") { page, _ in
            nextPage = page
            return nil
        })
        let rest = try #require(ActiveDocumentContext.pdfExcerpt(pdf, title: "Fixture.pdf", start: try #require(nextPage)))
        #expect(first.coverage.lastPage == 8)
        #expect(rest.coverage.firstPage == 9)
        #expect(rest.coverage.lastPage == 12)
        #expect(rest.text.contains("Document fixture marker 12"))
        #expect(ActiveDocumentContext.pdfExcerpt(pdf, title: "Fixture.pdf", pages: 13...14) == nil)
    }

    @Test func outOfRangePDFPagesReportActualPageCountWithoutReading() throws {
        let pdf = try makePDF(pageCount: 3, imageOnlyPages: [1, 2, 3])
        let result = ActiveDocumentContext.pdfReading(pdf, title: "Fixture.pdf", pages: Int.max...Int.max, recognize: { _ in
            Issue.record("The request should not visit any page")
            return nil
        })
        guard case .pageOutOfRange(let count) = result else {
            Issue.record("Expected the actual page count for an out-of-range request")
            return
        }
        #expect(count == 3)
        #expect(ActiveDocumentContext.pdfExcerpt(pdf, title: "Fixture.pdf", start: Int.max) == nil)
        let overlap = ActiveDocumentContext.pdfReading(pdf, title: "Fixture.pdf", pages: 2...99, recognize: { _ in nil })
        #expect(overlap?.excerpt?.coverage.firstPage == 2)
        #expect(overlap?.excerpt?.coverage.lastPage == 3)
    }

    @Test func imageOnlyPagesDiscloseMissingTextAndPreserveBatchProgress() throws {
        let pdf = try makePDF(pageCount: 10, imageOnlyPages: Set(1...8).union([10]))
        var nextPage: Int?
        let first = try #require(ActiveDocumentContext.pdfExcerpt(pdf, title: "Mixed fixture.pdf") { page, offset in
            #expect(offset == 0)
            nextPage = page
            return nil
        })
        #expect(first.text.isEmpty)
        #expect(first.coverage.pagesWithoutText == Array(1...8))
        #expect(first.coverage.detail.contains("No selectable text on pages"))
        #expect(first.prompt == nil)

        let next = try #require(ActiveDocumentContext.pdfExcerpt(pdf, title: "Mixed fixture.pdf",
                                                                start: try #require(nextPage)))
        #expect(next.coverage.firstPage == 9)
        #expect(next.coverage.lastPage == 10)
        #expect(next.coverage.pagesWithoutText == [10])
        #expect(next.text.contains("Document fixture marker 9"))
        #expect(next.prompt?.contains("No selectable text on page 10") == true)
        #expect(!next.coverage.hasMore)
    }

    @Test func scannedPDFTextIsRecognizedAndLabeledSeparately() throws {
        let pdf = try makePDF(pageCount: 3, imageOnlyPages: [3],
                              scannedPages: [2: "Scanned fixture indigo lantern"])
        #expect(pdf.page(at: 1)?.string?.isEmpty != false)
        let result = try #require(ActiveDocumentContext.pdfExcerpt(pdf, title: "Scan fixture.pdf"))
        #expect(result.text.contains("[PDF page 1]\nDocument fixture marker 1"))
        #expect(result.text.contains("[PDF page 2 · OCR]\nScanned fixture indigo lantern"))
        #expect(result.coverage.ocrPages == [2])
        #expect(result.coverage.pagesWithoutText == [3])
        #expect(result.coverage.detail.contains("OCR on page 2"))
        #expect(result.prompt?.contains("No selectable text on page 3") == true)
        let decoded = try JSONDecoder().decode(ActiveDocumentContext.Coverage.self,
                                               from: JSONEncoder().encode(result.coverage))
        #expect(decoded == result.coverage)
    }

    @Test func cancellationDropsPartialPDFAndSkipsRemainingPages() async throws {
        let data = try #require(try makePDF(pageCount: 3, imageOnlyPages: [2, 3]).dataRepresentation())
        let (excerpt, recognitionCount) = try await Task.detached {
            let pdf = try #require(PDFDocument(data: data))
            var calls = 0
            let result = ActiveDocumentContext.pdfExcerpt(pdf, title: "Cancelled fixture.pdf", recognize: { _ in
                calls += 1
                withUnsafeCurrentTask { $0?.cancel() }
                return "Recognition finished after cancellation"
            })
            return (result, calls)
        }.value
        #expect(excerpt == nil)
        #expect(recognitionCount == 1)
    }

    @Test func sameSizeInPlaceEditWithRestoredTimestampChangesRevision() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Revision fixture.pdf")
        var pdf = try #require(try makePDF(pageCount: 1).dataRepresentation())
        let comment = pdf.count
        pdf.append(Data("\n% amber comet\n".utf8))
        try pdf.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                              ofItemAtPath: file.path)
        let before = try #require(ActiveDocumentContext.fileRevision(file))

        let handle = try FileHandle(forWritingTo: file)
        try handle.seek(toOffset: UInt64(comment))
        try handle.write(contentsOf: Data("\n% silver moon\n".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: before.modified], ofItemAtPath: file.path)

        let after = try #require(ActiveDocumentContext.fileRevision(file))
        #expect(after.bytes == before.bytes)
        #expect(after.modified == before.modified)
        #expect(after.fileNumber == before.fileNumber)
        #expect(after != before)
    }

    @Test func storesCoverageWithoutDocumentContent() throws {
        let excerpt = try #require(ActiveDocumentContext.pdfExcerpt(try makePDF(pageCount: 1), title: "Fixture.pdf"))
        let message = ChatMessage(id: UUID(), role: .assistant, text: "Summary", createdAt: Date(), activeDocument: excerpt.coverage)
        let data = try JSONEncoder().encode(message)
        #expect(try JSONDecoder().decode(ChatMessage.self, from: data).activeDocument == excerpt.coverage)
        #expect(!String(decoding: data, as: UTF8.self).contains("Document fixture marker"))
    }

    @Test func browserContinuationKeepsItsSourceAndDisclosesTheReadingLimit() throws {
        let address = try #require(URL(string: "https://example.com/article"))
        let beginning = String(repeating: "a", count: ActiveDocumentContext.characterLimit - 1)
        let text = beginning + "🟢 continuation marker"
        let first = try #require(ActiveDocumentContext.webExcerpt(title: "Article", text: text, limited: true,
            address: address, processIdentifier: 42, windowIdentity: 10, webAreaIdentity: 11))
        #expect(first.text == beginning)
        #expect(first.coverage.hasMore)
        let continuation = try #require(first.continuation)

        let next = try #require(ActiveDocumentContext.webExcerpt(title: "Article", text: text, limited: true,
            address: address, processIdentifier: 42, windowIdentity: 10, webAreaIdentity: 11, prior: continuation))
        #expect(next.text == "🟢 continuation marker")
        #expect(!next.coverage.hasMore)
        #expect(next.coverage.detail.contains("Browser text limited"))
        #expect(next.prompt?.contains("Browser text limited") == true)

        #expect(ActiveDocumentContext.webExcerpt(title: "Article", text: text, limited: true,
            address: address, processIdentifier: 42, windowIdentity: 10, webAreaIdentity: 12, prior: continuation) == nil)
        #expect(ActiveDocumentContext.webExcerpt(title: "Article", text: text + " changed", limited: true,
            address: address, processIdentifier: 42, windowIdentity: 10, webAreaIdentity: 11, prior: continuation) == nil)
    }

    @Test func existingCoverageDecodesWithoutBrowserLimit() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000000","title":"Article","characters":42,"hasMore":false,"partialPage":false}"#
        let coverage = try JSONDecoder().decode(ActiveDocumentContext.Coverage.self, from: Data(json.utf8))
        #expect(coverage.browserTextLimited == nil)
        #expect(!coverage.detail.contains("limited"))
    }

    @Test func aSubsequentReadCanExpandTheVerifiedPrefix() throws {
        let address = try #require(URL(string: "https://example.com/long-article"))
        let prefix = String(repeating: "a", count: 48_000) + "🟢"
        let first = try #require(ActiveDocumentContext.webExcerpt(title: "Article", text: prefix, limited: true,
            address: address, processIdentifier: 42, windowIdentity: 10, webAreaIdentity: 11,
            readBytes: 48_004, nextReadBytes: 96_008))
        let lastInBatch = try #require(ActiveDocumentContext.webExcerpt(title: "Article", text: prefix, limited: true,
            address: address, processIdentifier: 42, windowIdentity: 10, webAreaIdentity: 11,
            prior: try #require(first.continuation), readBytes: 48_004, nextReadBytes: 96_008))
        #expect(lastInBatch.text == "🟢")
        #expect(lastInBatch.coverage.hasMore)
        #expect(lastInBatch.coverage.browserTextLimited != true)

        let expand = try #require(lastInBatch.continuation)
        let extended = try #require(ActiveDocumentContext.webExcerpt(title: "Article", text: prefix + "🟣 next section", limited: false,
            address: address, processIdentifier: 42, windowIdentity: 10, webAreaIdentity: 11, prior: expand, readBytes: 96_008))
        #expect(extended.text == "🟣 next section")
        #expect(!extended.coverage.hasMore)
        #expect(ActiveDocumentContext.webExcerpt(title: "Article", text: "changed " + prefix + "🟣 next section", limited: false,
            address: address, processIdentifier: 42, windowIdentity: 10, webAreaIdentity: 11, prior: expand, readBytes: 96_008) == nil)
    }

    private func makePDF(pageCount: Int, imageOnlyPages: Set<Int> = [],
                         scannedPages: [Int: String] = [:]) throws -> PDFDocument {
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for page in 1...pageCount {
            context.beginPDFPage(nil)
            if imageOnlyPages.contains(page) {
                context.fill(CGRect(x: 72, y: 660, width: 180, height: 60))
            } else if let scannedText = scannedPages[page] {
                let raster = try #require(CGContext(data: nil, width: 1000, height: 140, bitsPerComponent: 8,
                                                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                raster.setFillColor(CGColor(gray: 1, alpha: 1))
                raster.fill(CGRect(x: 0, y: 0, width: 1000, height: 140))
                raster.textPosition = CGPoint(x: 40, y: 52)
                let scanFont = CTFontCreateWithName("Helvetica" as CFString, 36, nil)
                let line = NSAttributedString(string: scannedText, attributes: [.init(kCTFontAttributeName as String): scanFont])
                CTLineDraw(CTLineCreateWithAttributedString(line), raster)
                context.draw(try #require(raster.makeImage()), in: CGRect(x: 50, y: 645, width: 500, height: 70))
            } else {
                context.textPosition = CGPoint(x: 72, y: 720)
                let line = NSAttributedString(string: "Document fixture marker \(page)", attributes: [.init(kCTFontAttributeName as String): font])
                CTLineDraw(CTLineCreateWithAttributedString(line), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return try #require(PDFDocument(data: data as Data))
    }
}

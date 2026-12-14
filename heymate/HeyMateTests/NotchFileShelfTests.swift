import AppKit
import Foundation
import Testing
@testable import HeyMate

@MainActor
struct NotchFileShelfTests {
    @Test func aShelfDropRetainsAnIndependentCopyAcrossReopen() throws {
        try withFolder { root in
            let source = root.appendingPathComponent("Report.txt")
            try Data("fixture".utf8).write(to: source)
            let directory = root.appendingPathComponent("Shelf", isDirectory: true)
            let shelf = NotchFileShelf(directory: directory)

            #expect(shelf.receive([source]))
            #expect(shelf.consumeDropReaction())
            #expect(!shelf.consumeDropReaction())
            #expect(shelf.pending.count == 1)
            shelf.keepPending()
            #expect(shelf.pending.isEmpty)

            let reopened = NotchFileShelf(directory: directory)
            let copy = try #require(reopened.entries.first)
            #expect(copy != source)
            #expect(try Data(contentsOf: copy) == Data("fixture".utf8))
            #expect(FileManager.default.fileExists(atPath: source.path))
        }
    }

    @Test func consecutiveDropsKeepBothFilesAvailableForAnAction() throws {
        try withFolder { root in
            let first = root.appendingPathComponent("First.txt")
            let second = root.appendingPathComponent("Second.txt")
            try Data("one".utf8).write(to: first)
            try Data("two".utf8).write(to: second)
            let shelf = NotchFileShelf(directory: root.appendingPathComponent("Shelf"))

            #expect(shelf.receive([first]))
            #expect(shelf.consumeDropReaction())
            #expect(shelf.receive([second]))
            #expect(shelf.consumeDropReaction())
            #expect(!shelf.consumeDropReaction())
            #expect(shelf.pending.map(\.lastPathComponent) == ["Second.txt", "First.txt"])
            shelf.keepPending()
            #expect(shelf.pending.isEmpty)
            #expect(shelf.entries.count == 2)
        }
    }

    @Test func attachmentClearsOnlyCopiesSuccessfullyHandedOff() throws {
        try withFolder { root in
            let first = root.appendingPathComponent("A.txt")
            let second = root.appendingPathComponent("B.txt")
            try Data("a".utf8).write(to: first)
            try Data("b".utf8).write(to: second)
            let shelf = NotchFileShelf(directory: root.appendingPathComponent("Shelf"))
            #expect(shelf.receive([first, second]))
            let copies = shelf.pending
            var calls = 0
            #expect(shelf.attach(copies) { url in
                calls += 1
                return url.lastPathComponent == "B.txt" ? "The mate folder is unavailable." : nil
            })
            #expect(calls == 2)
            #expect(shelf.entries.map(\.lastPathComponent) == ["B.txt"])
            #expect(shelf.pending.map(\.lastPathComponent) == ["B.txt"])
            #expect(FileManager.default.fileExists(atPath: first.path))
            #expect(FileManager.default.fileExists(atPath: second.path))
        }
    }

    @Test func nativeDropDecodingIgnoresWebURLs() throws {
        try withFolder { root in
            let file = root.appendingPathComponent("Report.txt")
            try Data("fixture".utf8).write(to: file)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let web = try #require(URL(string: "https://example.com/file"))
            #expect(board.writeObjects([file as NSURL, web as NSURL]))
            #expect(NotchFileShelf.fileURLs(on: board).map(\.path) == [file.path])
        }
    }

    @Test func shelfDoesNotAdoptAnExternalDirectoryThroughASymbolicLink() throws {
        try withFolder { root in
            let external = root.appendingPathComponent("External", isDirectory: true)
            try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
            let original = external.appendingPathComponent("Original.txt")
            try Data("original".utf8).write(to: original)
            let shelfPath = root.appendingPathComponent("Shelf", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: shelfPath, withDestinationURL: external)
            let shelf = NotchFileShelf(directory: shelfPath)
            #expect(shelf.entries.isEmpty)
            #expect(!shelf.receive([original]))
            #expect(try Data(contentsOf: original) == Data("original".utf8))
        }
    }

    private func withFolder(_ run: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try run(root)
    }
}

struct FileDropMouthTests {
    @MainActor @Test func mainThreadRunsAppKitCallbacksInPlace() {
        var ran = false
        let value = MainThread.run { ran = true; return 7 }
        #expect(ran)
        #expect(value == 7)
    }

    @Test func panelHangsFromTheNotchFlushWithTheTopEdge() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let frame = FileDropMouthController.frame(notchMidX: 756, screen: screen, height: 300)
        #expect(frame.midX == 756)
        #expect(frame.maxY == screen.maxY)
        #expect(frame.height == 300)
        // A second display to the left: still on that display's top edge.
        let side = CGRect(x: -1920, y: 200, width: 1920, height: 1080)
        let other = FileDropMouthController.frame(notchMidX: side.midX, screen: side, height: 300)
        #expect(other.maxY == side.maxY)
        #expect(side.contains(other))
    }

    @Test func panelHeightMakesRoomForTheNotch() {
        let plain = FileDropMouthController.panelHeight(files: 2, hasNotice: false)
        #expect(FileDropMouthController.panelHeight(files: 2, hasNotice: false, topInset: 38) == plain + 38)
        #expect(FileDropMouthController.panelHeight(files: 0, hasNotice: false, topInset: 38)
                == FileDropMouthController.panelSize.height + 38)
    }

    @Test func shelfKeepsEachFileOnceUpToTheLimit() {
        let a = URL(fileURLWithPath: "/tmp/a.txt"), b = URL(fileURLWithPath: "/tmp/b.txt")
        let first = FileDropMouthController.shelf([], adding: [a, b])
        #expect(first.files == [a, b])
        let again = FileDropMouthController.shelf(first.files, adding: [URL(fileURLWithPath: "/tmp/./a.txt")])
        #expect(again.files == [a, b])
        #expect(!again.overflow)
        let many = (0..<30).map { URL(fileURLWithPath: "/tmp/f\($0).txt") }
        let full = FileDropMouthController.shelf([a], adding: many)
        #expect(full.files.count == MateFileDrop.maximumItems)
        #expect(full.overflow)
    }

    @Test func shelfGrowsWithItsRowsThenScrolls() {
        let empty = FileDropMouthController.panelHeight(files: 0, hasNotice: false)
        let one = FileDropMouthController.panelHeight(files: 1, hasNotice: false)
        let four = FileDropMouthController.panelHeight(files: 4, hasNotice: false)
        let twenty = FileDropMouthController.panelHeight(files: 20, hasNotice: false)
        #expect(empty == FileDropMouthController.panelSize.height)
        #expect(four > one)
        #expect(twenty == four)
    }
}

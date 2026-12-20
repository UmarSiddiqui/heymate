//
//  ExplanationStreamingTests.swift
//  HeyMateTests
//
//  A drawing beat runs as it streams: its line as soon as "say" arrives,
//  each op as soon as it closes, and the source only ever grows.
//

import Foundation
import Testing
@testable import HeyMate

struct ExplanationStreamingTests {

    private let reply = ExplanationProgram.fence + #"""
    {"id":"lay-track","say":"A steam train on its track.","ops":[{"op":"figure","id":"railway","args":[280,165,900,700,{"turn":54}]},{"op":"part","figure":"railway","id":"track","kind":"group","options":{"name":"Track"}},{"op":"part","figure":"railway","id":"sleepers","kind":"box","options":{"parent":{"ref":"track"},"at":[0,-0.5,0],"size":[0.8,0.08,0.1],"mat":"wood","copies":{"count":8,"step":[0,0,0.2]}}}]}
    {"id":"engine","say":"Then the green boiler.","ops":[{"op":"part","figure":"railway","id":"boiler","kind":"cyl","options":{"axis":"z","at":[0,0.1,0.3],"r":0.24,"h":0.8,"mat":"paint:#216b52"}},{"op":"part","figure":"railway","id":"chimney","kind":"cyl","options":{"at":[0,0.4,0.7],"r":0.06,"h":0.2,"mat":"iron"}}]}
    """# + "\n```"

    @Test func aBeatSpeaksAndDrawsEachOpBeforeItsLineEnds() throws {
        let whole = try #require(ExplanationProgram.compile(reply, availableIDs: [:]))
        #expect(whole.error == nil)
        #expect(whole.lines.count == 2)

        var previous = ""
        var statementCounts: [Int] = []
        var firstLineAt: String.Index?
        for end in reply.indices {
            let soFar = String(reply[...end])
            guard let compiled = ExplanationProgram.compile(soFar, availableIDs: [:]) else { continue }
            #expect(compiled.error == nil)
            #expect(compiled.source.hasPrefix(previous), "the source never takes back what it drew")
            previous = compiled.source
            if firstLineAt == nil, !compiled.lines.isEmpty { firstLineAt = end }
            let count = compiled.source.components(separatedBy: "\n").count
            if statementCounts.last != count { statementCounts.append(count) }
        }
        #expect(previous == whole.source)
        // The first line starts long before its row ends, and ops arrive one by one.
        let firstRowEnd = try #require(reply.range(of: "}]}\n")).lowerBound
        #expect(try #require(firstLineAt) < firstRowEnd)
        #expect(statementCounts.count >= 7)
    }

    @Test func aPartWithoutAFigureGoesOnTheLatestFigure() throws {
        let reply = ExplanationProgram.fence + #"""
        {"id":"a","say":"A cup.","ops":[{"op":"figure","id":"cup","args":[10,10,400,300,{}]},{"op":"part","id":"body","kind":"cyl","options":{"r":0.3,"h":0.5}}]}
        {"id":"b","say":"Its saucer.","ops":[{"op":"part","id":"saucer","kind":"cyl","options":{"r":0.5,"h":0.04}}]}
        """# + "\n```"
        let compiled = try #require(ExplanationProgram.compile(reply, availableIDs: [:]))
        #expect(compiled.error == nil)
        let named = try #require(ExplanationProgram.compile(reply.replacingOccurrences(of: #""op":"part","#, with: #""op":"part","figure":"cup","#), availableIDs: [:]))
        #expect(compiled.source == named.source)
        // A follow-up with one figure on screen adds to it too.
        let followUp = ExplanationProgram.fence + #"{"id":"c","say":"A spoon.","ops":[{"op":"part","id":"spoon","kind":"box","options":{"size":[0.05,0.02,0.4]}}]}"# + "\n```"
        #expect(try #require(ExplanationProgram.compile(followUp, availableIDs: ["cup": "figure", "body": "cyl"])).error == nil)
    }

    @Test func aBadOpStopsTheStreamButKeepsWhatCameBefore() throws {
        let broken = ExplanationProgram.fence + #"""
        {"id":"a","say":"A box.","ops":[{"op":"figure","id":"f","args":[10,10,400,300,{}]},{"op":"part","figure":"f","id":"b","kind":"box","options":{"size":[0.2,0.2,0.2]}},{"op":"call","target":"nowhere","method":"spin","args":[{"axis":"y"}]}]}
        {"id":"b2","say":"Never reached.","ops":[]}
        """# + "\n```"
        let compiled = try #require(ExplanationProgram.compile(broken, availableIDs: [:]))
        #expect(compiled.error != nil)
        #expect(compiled.lines == ["A box."])
        #expect(compiled.inventory["b"] != nil)
        #expect(compiled.rows.count == 1)
        let kept = try #require(JSONSerialization.jsonObject(with: Data(compiled.rows[0].utf8)) as? [String: Any])
        #expect((kept["ops"] as? [Any])?.count == 2)
    }

    /// 2026-12-19: "make the train move" drew nothing after a 51 s wait. The model
    /// spun the copied wheels by their live ids ("st1p71"), which only the live
    /// 3D state lists, so the whole follow-up was refused as unknown ids.
    @Test func aFollowUpCanMoveAPartByItsLiveID() throws {
        let live = #"[{"id":"st1","parts":[{"id":"st1p71"},{"id":"boiler"}]}]"#
        let ids = ExplainerWindowController.liveIDs(fromInspection: live)
        #expect(ids == ["st1": "figure", "st1p71": "part", "boiler": "part"])
        let followUp = ExplanationProgram.fence + #"""
        {"id":"roll","say":"The wheels turn.","ops":[{"op":"call","target":"st1p71","method":"spin","args":[{"axis":"x","period":1.6}]}]}
        """# + "\n```"
        #expect(try #require(ExplanationProgram.compile(followUp, availableIDs: ["railway": "figure"])).error != nil)
        let compiled = try #require(ExplanationProgram.compile(followUp, availableIDs: ids.merging(["railway": "figure"]) { a, _ in a }))
        #expect(compiled.error == nil)
        #expect(compiled.lines.count == 1)
    }
}

extension ExplanationStreamingTests {
    @Test func aDrawingCanPinARealPhotoButNeverFetchAPage() throws {
        let reply = ExplanationProgram.fence + #"""
        {"id":"a","say":"Start at the lake.","ops":[{"op":"paper","id":"card","args":[100,100,600,400,{"title":"Trip"}]},{"op":"photo","args":[{"ref":"card","field":"x","add":20},{"ref":"card","field":"y","add":20},180,120,"Hoan Kiem Lake Hanoi","Day 1",{"tilt":-3,"from":"https://example.com"}]}]}
        """# + "\n```"
        let compiled = try #require(ExplanationProgram.compile(reply, availableIDs: [:]))
        #expect(compiled.error == nil)
        #expect(compiled.source.contains("photo("))
        #expect(compiled.source.contains("Hoan Kiem Lake Hanoi"))
        #expect(!compiled.source.contains("example.com"))
        let url = ExplanationProgram.fence + #"{"id":"a","say":"A page.","ops":[{"op":"photo","args":[10,10,100,100,"https://example.com/x.jpg"]}]}"# + "\n```"
        #expect(try #require(ExplanationProgram.compile(url, availableIDs: [:])).error != nil)
    }
}

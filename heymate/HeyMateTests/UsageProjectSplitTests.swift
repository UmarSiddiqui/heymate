import Foundation
import Testing
@testable import HeyMate

struct UsageProjectSplitTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let now = ISO8601DateFormatter().date(from: "2026-12-04T12:00:00Z")!
    private var since: Date { UsageSplitRange.month.start(now: now, calendar: calendar) }

    @Test func codexCountsGrowthOncePerSessionFolder() {
        let lines: [Substring] = [
            #"{"timestamp":"2026-12-04T10:00:00.000Z","type":"session_meta","payload":{"cwd":"/Users/x/Projects/admin.xada"}}"#,
            #"{"timestamp":"2026-12-04T10:01:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":100}}}}"#,
            // A repeated event adds nothing.
            #"{"timestamp":"2026-12-04T10:01:01.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":100}}}}"#,
            #"{"timestamp":"2026-12-04T10:02:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":250}}}}"#,
        ]
        let tally = UsageProjectLogParser.codex(lines: lines, since: since, calendar: calendar)
        let shares = tally.shares(.today, now: now, calendar: calendar)
        #expect(shares == [UsageProjectShare(name: "admin.xada", tokens: 250, percent: 100, otherCount: 0)])
    }

    @Test func claudeCountsEachMessageOnceAndReadsIterations() {
        let lines: [Substring] = [
            #"{"timestamp":"2026-12-04T09:00:00.000Z","cwd":"/Users/x/a","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":20}}}"#,
            #"{"timestamp":"2026-12-04T09:00:01.000Z","cwd":"/Users/x/a","message":{"id":"m1","usage":{"input_tokens":10,"output_tokens":20}}}"#,
            #"{"timestamp":"2026-12-04T09:05:00.000Z","cwd":"/Users/x/b","message":{"id":"m2","usage":{"input_tokens":0,"output_tokens":0,"iterations":[{"input_tokens":5,"output_tokens":5,"cache_read_input_tokens":80}]}}}"#,
        ]
        let tally = UsageProjectLogParser.claude(lines: lines, since: since, calendar: calendar)
        let shares = tally.shares(.today, now: now, calendar: calendar)
        #expect(shares.map(\.name) == ["b", "a"])
        #expect(shares.map(\.tokens) == [90, 30])
        #expect(shares.map(\.percent) == [75, 25])
    }

    @Test func rangesAndOtherRow() {
        var tally = UsageProjectTally()
        let today = calendar.startOfDay(for: now)
        let tenDaysAgo = calendar.date(byAdding: .day, value: -10, to: today)!
        for (index, name) in ["a", "b", "c", "d", "e", "f"].enumerated() {
            tally.add(600 - index * 100, project: name, day: today)
        }
        tally.add(5_000, project: "old", day: tenDaysAgo)
        let todayShares = tally.shares(.today, now: now, calendar: calendar)
        #expect(todayShares.map(\.name) == ["a", "b", "c", "d", "Other"])
        #expect(todayShares.last?.otherCount == 2)
        #expect(tally.shares(.week, now: now, calendar: calendar).contains { $0.name == "old" } == false)
        #expect(tally.shares(.month, now: now, calendar: calendar).first?.name == "old")
    }

    @Test func homeFolderReadsAsHome() {
        #expect(UsageProjectLogParser.projectName(cwd: "/Users/x", home: "/Users/x") == "Home")
        #expect(UsageProjectLogParser.projectName(cwd: "/Users/x/Projects/mcp.xada/", home: "/Users/x") == "mcp.xada")
    }

    @Test func elapsedText() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(NotchUsageView.elapsedText(from: start, to: start.addingTimeInterval(17 * 60)) == "17 min")
        #expect(NotchUsageView.elapsedText(from: start, to: start.addingTimeInterval(125 * 60)) == "2 h 5 min")
        #expect(NotchUsageView.elapsedText(from: start, to: start.addingTimeInterval(-5)) == nil)
    }
}

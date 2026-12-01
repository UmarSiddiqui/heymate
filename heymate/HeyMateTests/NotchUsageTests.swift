import Foundation
import CoreGraphics
import SwiftUI
import Testing
@testable import HeyMate

struct NotchUsageTests {
    @Test func resetLabelsKeepMissingAndElapsedResetsDistinct() {
        let now = Date(timeIntervalSince1970: 1800000000)
        #expect(NotchUsageResetText.label(nil, now: now) == "Reset time unavailable")
        #expect(NotchUsageResetText.label(now, now: now) == "Reset passed · refresh needed")
        #expect(NotchUsageResetText.label(now.addingTimeInterval(-60), now: now) == "Reset passed · refresh needed")
        #expect(NotchUsageResetText.label(now.addingTimeInterval(30), now: now) == "Resets in <1m")
    }

    @Test func resetCountdownRetainsMinutesAndHours() {
        let now = Date(timeIntervalSince1970: 1800000000)
        #expect(NotchUsageResetText.label(now.addingTimeInterval(45 * 60), now: now) == "Resets in 45m")
        #expect(NotchUsageResetText.label(now.addingTimeInterval(3 * 3600 + 15 * 60), now: now) == "Resets in 3h 15m")
        #expect(NotchUsageResetText.label(now.addingTimeInterval(47 * 3600), now: now) == "Resets in 47h")
        #expect(NotchUsageResetText.label(now.addingTimeInterval(49 * 3600), now: now) == "Resets in 2d 1h")
    }

    @Test func invalidResetTimestampsKeepTheQuotaReading() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let windows = try NotchUsageParser.parse(Data("""
        {"rate_limit":{
            "primary_window":{"used_percent":30,"reset_at":true,"reset_after_seconds":120},
            "secondary_window":{"used_percent":80,"reset_at":1e100,"reset_after_seconds":1e100}
        }}
        """.utf8), provider: .codex, now: now)
        #expect(windows.map(\.usedPercent) == [30, 80])
        #expect(windows[0].reportedReset == now.addingTimeInterval(120))
        #expect(windows[1].reportedReset == nil)
        #expect(NotchUsageParser.date(1_800_000_000_000) == now)
        #expect(NotchUsageParser.date(1_800_000_000) == now)
        let cached = NotchUsageWindow(id: "old", title: "Weekly", usedPercent: 80,
                                      resetsAt: Date(timeIntervalSince1970: 1e100))
        #expect(cached.reportedReset == nil)
        #expect(NotchUsageResetText.label(cached.resetsAt, now: now) == "Reset time unavailable")
    }

    @Test func codexKeepsZeroAndBothWindows() throws {
        let data = Data(#"{"rate_limit":{"primary_window":{"used_percent":0,"reset_at":1900000000},"secondary_window":{"used_percent":72,"reset_at":1900500000}}}"#.utf8)
        let windows = try NotchUsageParser.parse(data, provider: .codex)
        #expect(windows.count == 2)
        #expect(windows[0].usedPercent == 0)
        #expect(windows[1].fraction == 0.72)
        #expect(windows[0].resetsAt == Date(timeIntervalSince1970: 1900000000))
    }

    @Test func codexKeepsExtraLimitsSeparateAndUsesRelativeResetTime() throws {
        let now = Date(timeIntervalSince1970: 1800000000)
        let data = Data("""
        {
          "rate_limit": {"primary_window": {"used_percent": 8, "limit_window_seconds": 18000}},
          "additional_rate_limits": [
            {"limit_name": "Spark", "rate_limit": {"primary_window": {"used_percent": 42, "reset_after_seconds": 120}}},
            {"limit_name": "GPT-5.3-Codex-Spark", "rate_limit": {"primary_window": {"used_percent": 50}}}
          ],
          "code_review_rate_limit": {"secondary_window": {"used_percent": 24, "limit_window_seconds": 604800}}
        }
        """.utf8)
        let windows = try NotchUsageParser.parse(data, provider: .codex, now: now)
        #expect(windows.map(\.id) == ["primary_window", "spark_primary_window", "review_secondary_window"])
        #expect(windows.map(\.usedPercent) == [8, 42, 24])
        #expect(windows[1].resetsAt == now.addingTimeInterval(120))
        #expect(windows[2].title == "Code review · Weekly")
    }

    @Test func codexShowsNamedBucketsAndWorkspaceCapacityAlongsideBaseUsage() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let data = Data(#"""
        {"rate_limit":{"primary_window":{"used_percent":8}},"additional_rate_limits":[
          {"limit_name":"Model reserve","metered_feature":"reserve_a","rate_limit":{"primary_window":{"used_percent":20,"reset_after_seconds":120}}},
          {"limit_name":"Model reserve","metered_feature":"reserve_b","rate_limit":{"primary_window":{"used_percent":40,"reset_after_seconds":240}}},
          {"metered_feature":"future_model","rate_limit":{"secondary_window":{"used_percent":60}}}],
          "spend_control":{"individual_limit":{"used_percent":"32","reset_after_seconds":3600}}}
        """#.utf8)
        let windows = try NotchUsageParser.parse(data, provider: .codex, now: now)
        #expect(windows.map(\.id) == ["primary_window", "extra:reserve_a:primary_window", "extra:reserve_b:primary_window",
                                      "extra:future_model:secondary_window", "workspace_credits"])
        #expect(windows.map(\.usedPercent) == [8, 20, 40, 60, 32])
        #expect(windows[1].title == "Model reserve · Session")
        #expect(windows[2].resetsAt == now.addingTimeInterval(240))
        #expect(windows[4].resetsAt == now.addingTimeInterval(3600))
    }

    @Test func codexResetCreditsDistinguishUnknownZeroAndListedExpiry() {
        let now = Date(timeIntervalSince1970: 1800000000)
        #expect(NotchUsageResetCredits.codex(from: Data(#"{"error":"unsupported"}"#.utf8), now: now) == nil)
        #expect(NotchUsageResetCredits.codex(from: Data(#"{"available_count":0}"#.utf8), now: now)?.available == 0)
        let available = NotchUsageResetCredits.codex(from: Data("""
        {"available_count":2,"credits":[
          {"status":"used","expires_at":1800000020},
          {"status":"available","expires_at":1799990000},
          {"status":"available","expires_at":1800000060}
        ]}
        """.utf8), now: now)
        #expect(available?.available == 2)
        #expect(available?.nextExpiration == now.addingTimeInterval(60))
        #expect(NotchUsageResetCredits.codexUsageSummary(from: Data(#"{"rate_limit_reset_credits":{"available_count":3}}"#.utf8), now: now)?.available == 3)
        #expect(NotchUsageResetCredits.codexUsageSummary(from: Data(#"{"rate_limit_reset_credits":{"available_count":0}}"#.utf8), now: now)?.available == 0)
        #expect(NotchUsageResetCredits.codexUsageSummary(from: Data(#"{"rate_limit_reset_credits":null}"#.utf8), now: now) == nil)
    }

    @Test func currentResetCreditsHonorTheNewestReadingAndItsExpiration() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let zero = NotchUsageResetCredits(available: 0, nextExpiration: nil)
        let detailed = NotchUsageResetCredits(available: 2, nextExpiration: now.addingTimeInterval(10))
        let detail = NotchUsageResetCredits.Observation(credits: detailed, date: now.addingTimeInterval(-5))
        let summary = NotchUsageResetCredits.Observation(credits: zero, date: now)
        #expect(NotchUsageResetCredits.current(detail: detail, summary: summary, now: now) == zero)
        #expect(NotchUsageResetCredits.current(detail: detail, summary: nil, now: now) == detailed)

        let olderSummary = NotchUsageResetCredits.Observation(credits: zero, date: now.addingTimeInterval(-20))
        #expect(NotchUsageResetCredits.current(detail: detail, summary: olderSummary,
                                               now: now.addingTimeInterval(10)) == nil)
        #expect(NotchUsageResetCredits.current(detail: nil, summary: summary,
                                               now: now.addingTimeInterval(301)) == nil)
    }

    @Test func homeHangsFromTheNotchAndStaysOnScreen() {
        let screen = CGRect(x: -1512, y: 0, width: 1512, height: 982)
        let visible = CGRect(x: -1512, y: 0, width: 1512, height: 944)
        let notch = CGRect(x: -856, y: 944, width: 200, height: 38)
        let resting = NotchHomeLayout.frame(notch: notch, screen: screen, visible: visible, docked: true, spread: false)
        #expect(resting.maxY == screen.maxY)
        #expect(resting.midX == notch.midX)
        #expect(resting.size == NotchHomeLayout.restingSize)
        let spread = NotchHomeLayout.frame(notch: notch, screen: screen, visible: visible, docked: true, spread: true)
        #expect(spread.maxY == screen.maxY)
        #expect(spread.width > resting.width)
        #expect(spread.height > resting.height)
        #expect(spread.minX >= visible.minX + NotchHomeLayout.gap)
        #expect(spread.maxX <= visible.maxX - NotchHomeLayout.gap)
        let launch = NotchHomeLayout.launchFrame(for: resting, from: notch)
        // Opening only grows downward: no sideways travel.
        #expect(launch.minX == resting.minX)
        #expect(launch.width == resting.width)
        #expect(launch.maxY == resting.maxY)
        #expect(launch.height == notch.height)
    }

    @Test func homeFloatsBelowTheMenuBarAndShrinksOnSmallScreens() {
        let screen = CGRect(x: 20, y: 40, width: 570, height: 500)
        let visible = CGRect(x: 20, y: 40, width: 570, height: 470)
        let notch = CGRect(x: 240, y: 510, width: 130, height: 30)
        let home = NotchHomeLayout.frame(notch: notch, screen: screen, visible: visible, docked: false, spread: true)
        #expect(home.maxY == visible.maxY - NotchHomeLayout.floatingDrop)
        #expect(visible.contains(home))
        #expect(home.minX == visible.minX + NotchHomeLayout.gap)
        #expect(home.width == visible.width - 2 * NotchHomeLayout.gap)
        #expect(home.minY == visible.minY + NotchHomeLayout.gap)
    }

    @Test func homeGreetingFollowsTheTimeOfDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func at(_ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: hour))!
        }
        #expect(NotchUnifiedHome.greetingLine(name: "Sam", date: at(8), calendar: calendar) == "Morning, Sam.")
        #expect(NotchUnifiedHome.greetingLine(name: "Sam", date: at(14), calendar: calendar) == "Afternoon, Sam.")
        #expect(NotchUnifiedHome.greetingLine(name: "Sam", date: at(22), calendar: calendar) == "Evening, Sam.")
        #expect(NotchUnifiedHome.greetingLine(name: nil, date: at(2), calendar: calendar) == "Evening.")
    }

    @Test func todayDeckSettlesInBothDirectionsAndUsesTheLiveGalleryCount() {
        let drawing = TodayDeckPhase.drawing(2)
        #expect(drawing.visibleCount(total: 3) == 2)
        #expect(drawing.visibleCount(total: 1) == 1)
        #expect(drawing.acceptsActions)
        #expect(drawing.settled == .gallery)
        #expect(drawing.settled.visibleCount(total: 6) == 6)

        let retracting = TodayDeckPhase.retracting(2)
        #expect(retracting.showsGallery)
        #expect(!retracting.acceptsActions)
        #expect(retracting.visibleCount(total: 6) == 2)
        #expect(retracting.settled == .stack)
        #expect(!retracting.settled.showsGallery)
        #expect(retracting.settled.visibleCount(total: 6) == 0)
    }

    @Test func expandedTodayDeckMovesInGroupsThenRetractsThePreviewIndividually() {
        #expect(TodayDeckPhase.drawCounts(from: 0, to: 3) == [1, 2, 3])
        #expect(TodayDeckPhase.drawCounts(from: 3, to: 6) == [4, 5, 6])
        #expect(TodayDeckPhase.retractCounts(from: 6) == [5, 4, 3, 2, 1, 0])
        #expect(TodayDeckPhase.retractCounts(from: 2) == [1, 0])
        #expect(TodayDeckPhase.retractCounts(from: 0).isEmpty)
        let longDraw = TodayDeckPhase.drawCounts(from: 3, to: 120)
        #expect(longDraw == [42, 81, 120])
        #expect(TodayDeckPhase.retractCounts(from: 120) == [81, 42, 3, 2, 1, 0])
    }

    @Test func todayHoverRemainsOnEitherSideOfThePlanAndIgnoresLateExits() {
        let first = UUID(), second = UUID()
        var hover = TodayPlanHover()
        hover.update(.suggestion, id: first, inside: true)
        hover.update(.plan, id: first, inside: true)
        hover.update(.suggestion, id: first, inside: false)
        #expect(hover.contains(first))
        hover.update(.suggestion, id: first, inside: true)
        hover.update(.plan, id: first, inside: false)
        #expect(hover.contains(first))

        hover.update(.suggestion, id: second, inside: true)
        hover.update(.suggestion, id: first, inside: false)
        #expect(!hover.contains(first))
        #expect(hover.contains(second))
        hover.update(.suggestion, id: second, inside: false)
        #expect(!hover.contains(second))
    }

    @Test func todayPlanStaysOpenWhenKeyboardOwnsItAndPointerMovesToAnotherSuggestion() {
        let first = UUID(), second = UUID()
        var hover = TodayPlanHover()
        hover.update(.suggestion, id: first, inside: true)
        hover.update(.suggestion, id: second, inside: true)
        hover.update(.suggestion, id: first, inside: false)
        #expect(hover.suggestionID == second)
        #expect(hover.keepsPlanOpen(first, keyboardPlanID: first))
        #expect(!hover.keepsPlanOpen(first, keyboardPlanID: nil))
        #expect(!hover.keepsPlanOpen(first, keyboardPlanID: second))
        #expect(hover.keepsPlanOpen(second, keyboardPlanID: nil))
    }

    @Test func missingFieldsDoNotTurnIntoZeroUsage() {
        for provider in NotchUsageProvider.allCases {
            #expect(throws: (any Error).self) { try NotchUsageParser.parse(Data("{}".utf8), provider: provider) }
        }
        #expect(throws: (any Error).self) {
            try NotchUsageParser.parse(Data(#"{"rate_limit":{"primary_window":{"used_percent":true}}}"#.utf8), provider: .codex)
        }
    }
    @Test func claudeSupportsFractionalResetTimesAndMissingWindow() throws {
        let windows = try NotchUsageParser.parse(Data(#"{"five_hour":{"utilization":23.5,"resets_at":"2030-01-01T12:00:00.000Z"},"seven_day":null}"#.utf8), provider: .claude)
        #expect(windows.count == 1)
        #expect(windows[0].usedPercent == 23.5)
        #expect(windows[0].resetsAt != nil)
    }
    @Test func claudeMergesCoreWindowsAndKeepsEachModelQuota() throws {
        let payload = Data("""
        {"five_hour":{"utilization":3,"resets_at":"2030-01-01T12:00:00.000Z"},
         "seven_day":{"utilization":22}, "seven_day_opus":{"utilization":19},
         "limits":[
            {"kind":"weekly_all","percent":true},
            {"kind":"session","percent":12.5},
            {"kind":"weekly_scoped","percent":48,"resets_at":"2030-01-02T08:00:00.000Z","scope":{"model":{"id":"fable-1","display_name":"Fable"}}},
            {"kind":"weekly_scoped","percent":61,"scope":{"model":{"id":"fable-2","display_name":"Fable"}}},
            {"kind":"weekly_scoped","percent":14,"scope":"changed"}
         ],"unknown":{"utilization":9}}
        """.utf8)
        let windows = try NotchUsageParser.parse(payload, provider: .claude)
        #expect(windows.prefix(2).map(\.id) == ["five_hour", "seven_day"])
        #expect(windows.prefix(2).map(\.usedPercent) == [12.5, 22])
        #expect(windows[0].reportedReset != nil)
        #expect(windows[1].reportedReset == nil)
        #expect(windows.map(\.id).count == Set(windows.map(\.id)).count)
        #expect(windows.filter { $0.title == "Fable · Weekly" }.map(\.usedPercent) == [48, 61])
        #expect(windows.contains { $0.id == "seven_day_opus" && $0.usedPercent == 19 })
        #expect(windows.contains { $0.title == "Scoped · Weekly" && $0.usedPercent == 14 })
        #expect(windows.count == 6)
    }

    @Test func claudeResetGrantsDistinguishAvailableZeroAndUnknown() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let data = Data("""
        {"cedar_ember":{"eligible":true,"grants":[
            {"id":"active","resets_left":2,"starts_at":1899999000,"ends_at":1900000060,"paused":false},
            {"id":"active","resets_left":2,"starts_at":1899999000,"ends_at":1900000060,"paused":false},
            {"id":"later-active","resets_left":1,"starts_at":1900000000,"ends_at":1900000090,"paused":false},
            {"id":"future","resets_left":1,"starts_at":1900000030,"ends_at":1900000090,"paused":false},
            {"id":"paused","resets_left":1,"starts_at":1899999000,"ends_at":1900000100,"paused":true},
            {"id":"expired","resets_left":1,"starts_at":1899999000,"ends_at":1900000000,"paused":false},
            {"id":"malformed","resets_left":true}
        ]}}
        """.utf8)
        let credits = NotchUsageResetCredits.claudeUsageSummary(from: data, now: now)
        #expect(credits == .init(available: 3, nextExpiration: now.addingTimeInterval(60)))
        #expect(NotchUsageResetCredits.claudeUsageSummary(from: data, now: now.addingTimeInterval(100))
            == .init(available: 0, nextExpiration: nil))
        for payload in [
            #"{"cedar_ember":null}"#,
            #"{"cedar_ember":{"eligible":true,"grants":[false]}}"#,
            #"{"cedar_ember":{"eligible":false,"ineligible_reason":"surface","grants":[]}}"#,
        ] {
            #expect(NotchUsageResetCredits.claudeUsageSummary(from: Data(payload.utf8), now: now) == nil)
        }
        let ineligible = Data(#"{"cedar_ember":{"eligible":false,"ineligible_reason":"tier","grants":[]}}"#.utf8)
        #expect(NotchUsageResetCredits.claudeUsageSummary(from: ineligible, now: now)
            == .init(available: 0, nextExpiration: nil))
    }

    @Test func cursorUsesAutoAndAPINotBlendedPercentage() throws {
        let windows = try NotchUsageParser.parse(Data(#"{"individualUsage":{"plan":{"autoPercentUsed":0,"apiPercentUsed":42,"totalPercentUsed":21}},"billingCycleEnd":"2030-01-01T12:00:00Z"}"#.utf8), provider: .cursor)
        #expect(windows.map(\.usedPercent) == [0, 42])
        #expect(windows[0].id == "auto")
    }
    @Test func cursorTeamLimitIsRatioAndOverageRingIsBounded() throws {
        let windows = try NotchUsageParser.parse(Data(#"{"individualUsage":{"overall":{"used":120,"limit":100}}}"#.utf8), provider: .cursor)
        #expect(windows[0].usedPercent == 120)
        #expect(windows[0].fraction == 1)
    }
    @Test func readingsBecomeStaleWhenOldOrResetPasses() {
        let now = Date(timeIntervalSince1970: 1800000000)
        let window = NotchUsageWindow(id: "test", title: "Test", usedPercent: 95, resetsAt: now.addingTimeInterval(60))
        let reading = NotchUsageReading(windows: [window], fetchedAt: now)
        #expect(!reading.isStale(at: now, for: window))
        #expect(reading.isStale(at: now.addingTimeInterval(61), for: window))
        #expect(!reading.isStale(at: now.addingTimeInterval(61)))
        let old = NotchUsageReading(windows: [], fetchedAt: now.addingTimeInterval(-301))
        #expect(old.isStale(at: now))
    }
    @MainActor @Test func legacyMicroAppsNeverStartFromSavedPreferences() {
        let defaults = UserDefaults(suiteName: "notch-tests-\(UUID())")!
        defaults.set(NotchMicroApp.allCases.map(\.rawValue) + ["shelf"], forKey: NotchActivityCenter.enabledMicroAppsPreferenceKey)
        let center = NotchActivityCenter(userDefaults: defaults)
        #expect(center.enabledMicroApps.isEmpty)
        center.setEnabled(true, for: .clipboard)
        #expect(!center.isEnabled(.clipboard))
        #expect(center.clipboardStore.entries.isEmpty)
    }
    @MainActor @Test func customSourceReadsPercentOrUsedOverLimit() throws {
        NotchCustomProviderRegistry.set([
            NotchCustomProviderSpec(id: "custom.a", name: "Gateway", url: "https://example.com/u", percentPath: "data.pct", resetPath: "data.reset"),
            NotchCustomProviderSpec(id: "custom.b", name: "Proxy", url: "https://example.com/u", usedPath: "items.0.used", limitPath: "items.0.limit")
        ])
        let a = try NotchUsageParser.parse(Data(#"{"data":{"pct":"42.5","reset":1900000000000}}"#.utf8), provider: .init(rawValue: "custom.a"))
        #expect(a[0].usedPercent == 42.5)
        #expect(a[0].resetsAt == Date(timeIntervalSince1970: 1900000000))
        let b = try NotchUsageParser.parse(Data(#"{"items":[{"used":30,"limit":120}]}"#.utf8), provider: .init(rawValue: "custom.b"))
        #expect(b[0].usedPercent == 25)
        #expect(throws: (any Error).self) { try NotchUsageParser.parse(Data("{}".utf8), provider: .init(rawValue: "custom.a")) }
    }
    @Test func customSourceRefusesPlainHTTPOffLocalhost() {
        #expect(NotchCustomProviderSpec(id: "x", name: "n", url: "http://example.com/u", percentPath: "p").endpoint == nil)
        #expect(NotchCustomProviderSpec(id: "x", name: "n", url: "http://localhost:8080/u", percentPath: "p").endpoint != nil)
        #expect(NotchCustomProviderSpec(id: "x", name: "n", url: "https://u:p@example.com/", percentPath: "p").endpoint == nil)
    }
}

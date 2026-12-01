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

    @Test func floatingHomeCardsFitWithoutCoveringTheNotchOrWindowGaps() {
        let screen = CGRect(x: -1440, y: 40, width: 1440, height: 860)
        let notch = CGRect(x: -1350, y: 715, width: 520, height: 200)
        let cards = NotchHomeCard.frames(below: notch, in: screen)
        #expect(cards.count == 3)
        #expect(cards.allSatisfy { screen.contains($0) && !$0.intersects(notch) })
        #expect(cards[1].maxY == NotchHomeCard.top(below: notch, in: screen))
        #expect(cards[0].maxY == cards[1].maxY - NotchHomeCard.wingDrop)
        #expect(cards[2].maxY == cards[0].maxY)
        for card in cards {
            let launch = NotchHomeCard.launchFrame(for: card, from: notch)
            #expect(launch.midX == notch.midX)
            #expect(launch.maxY == notch.minY)
            #expect(launch.size == card.size)
        }
        #expect(zip(cards, cards.dropFirst()).allSatisfy { $0.maxX < $1.minX })
        #expect(NotchHomeCard.frames(below: notch, in: CGRect(x: 0, y: 0, width: 600, height: 800)).isEmpty)
        #expect(NotchHomeCard.frames(below: CGRect(x: -1300, y: 120, width: 520, height: 800), in: screen).isEmpty)
        let narrowScreen = CGRect(x: 20, y: 40, width: 570, height: 500)
        let narrowNotch = CGRect(x: 240, y: 510, width: 130, height: 30)
        let compact = NotchHomeCard.compactFrame(below: narrowNotch, in: narrowScreen)
        #expect(narrowScreen.contains(compact))
        #expect(!narrowNotch.intersects(compact))
        #expect(compact.midX == narrowNotch.midX)
        #expect(compact.maxY == narrowNotch.minY - NotchHomeCard.notchGap)
    }

    @Test func todayDetailGrowsDownwardAndKeepsTheNotchDock() {
        let visible = CGRect(x: -900, y: 32, width: 900, height: 540)
        let notch = CGRect(x: -510, y: 572, width: 120, height: 32)
        let today = NotchHomeCard.frames(below: notch, in: visible)[1]
        let expanded = NotchHomeCard.expandedDetailFrame(today, height: 550, in: visible)
        #expect(expanded.maxY == today.maxY)
        #expect(expanded.minX == today.minX)
        #expect(expanded.width == today.width)
        #expect(expanded.height > today.height)
        #expect(expanded.minY == visible.minY + NotchHomeCard.gap)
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

    @Test func todayPlanSlidesBesideTheCardWhenThereIsRoom() {
        let centered = CGRect(x: -814, y: 868, width: 188, height: 32)
        let wide = CGRect(x: -1640, y: 40, width: 1840, height: 860)
        let initial = NotchHomeCard.frames(below: centered, in: wide)
        let expanded = NotchHomeCard.showingTodayPlan(in: initial, screen: wide)
        #expect(expanded[0] == initial[0])
        #expect(expanded[1].minX == initial[1].minX)
        #expect(expanded[1].maxY == initial[1].maxY)
        #expect(initial[1].width == NotchHomeCard.standardCardWidth)
        #expect(expanded[1].width - NotchHomeCard.standardCardWidth >= 240)
        #expect(expanded[1].width >= NotchHomeCard.todaySidecarMinimumWidth)
        #expect(expanded[1].maxX + NotchHomeCard.gap == expanded[2].minX)
        #expect(wide.contains(expanded[2]))

        let medium = CGRect(x: -1440, y: 40, width: 1440, height: 860)
        let mediumFrames = NotchHomeCard.frames(below: centered, in: medium)
        let withPlan = NotchHomeCard.showingTodayPlan(in: mediumFrames, screen: medium)
        #expect(withPlan[0] == mediumFrames[0])
        #expect(withPlan[1].minX == mediumFrames[1].minX)
        #expect(withPlan[1].maxY == mediumFrames[1].maxY)
        #expect(withPlan[1].width >= NotchHomeCard.todaySidecarMinimumWidth)
        #expect(withPlan[2].width < mediumFrames[2].width)
        #expect(withPlan[2].width >= 250)
        #expect(withPlan[1].maxX + NotchHomeCard.gap == withPlan[2].minX)
        #expect(medium.contains(withPlan[2]))

        let small = CGRect(x: -1360, y: 40, width: 1280, height: 860)
        let narrow = NotchHomeCard.frames(below: centered, in: small)
        let fallback = NotchHomeCard.showingTodayPlan(in: narrow, screen: small)
        #expect(fallback[1].width == narrow[1].width)
        #expect(fallback[1].height > narrow[1].height)
        #expect(fallback[2] == narrow[2])
    }

    @MainActor @Test func focusBackdropDimsEveryEdgeAndDrawsTheNotchDock() throws {
        let screen = CGRect(x: -500, y: 20, width: 320, height: 180)
        let anchor = CGRect(x: -396, y: 170, width: 112, height: 30)
        let renderer = ImageRenderer(content: NotchFocusBackdrop(
            screen: screen,
            dock: NotchHomeDock(anchor: anchor, card: NotchHomeCard.compactFrame(below: anchor, in: screen))
        ).frame(width: screen.width, height: screen.height))
        let image = try #require(renderer.cgImage)

        func alpha(x: Int, y: Int) throws -> UInt8 {
            let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
            var bytes = [UInt8](repeating: 0, count: 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try #require(CGContext(
                    data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return bytes[3]
        }

        for (x, y) in [(1, 1), (318, 1), (1, 178), (318, 178)] {
            #expect((130...178).contains(try alpha(x: x, y: y)))
        }
        #expect(try alpha(x: 160, y: 43) == 255)
    }
    @Test func notchDockJoinsTheHousingToTheCenterCardWithSafeInsets() {
        let screen = CGRect(x: -1440, y: 40, width: 1440, height: 860)
        let notch = CGRect(x: -1310, y: 868, width: 188, height: 32)
        let cards = NotchHomeCard.frames(below: notch, in: screen)
        let center = cards[1]
        let path = NotchHomeDock(anchor: notch, card: center).path(in: screen)
        let housingX = notch.midX - screen.minX
        let housingBottom = screen.maxY - notch.minY
        let cardTop = screen.maxY - center.maxY
        #expect(path.contains(CGPoint(x: housingX, y: housingBottom - 3)))
        #expect(path.contains(CGPoint(x: center.minX - screen.minX + 100, y: cardTop)))
        #expect(!path.contains(CGPoint(x: cards[0].midX - screen.minX, y: cardTop)))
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

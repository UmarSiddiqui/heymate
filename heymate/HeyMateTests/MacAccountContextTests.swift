//
//  MacAccountContextTests.swift
//  HeyMateTests
//
//  Calendar and Mail are read only for questions about them, and what
//  reaches the prompt is one readable line per event or message.
//

import Foundation
import Testing
@testable import HeyMate

struct MacAccountContextTests {

    @Test func screenQuestionsReadNothing() {
        #expect(MacAccountContext.topics(in: "what does this error mean?").isEmpty)
        #expect(MacAccountContext.topics(in: "why is my mac so slow").isEmpty)
    }

    @Test func calendarAndMailQuestionsAreRecognised() {
        #expect(MacAccountContext.topics(in: "Am I free tomorrow afternoon?") == [.calendar])
        #expect(MacAccountContext.topics(in: "what's in my Gmail inbox") == [.mail])
        #expect(MacAccountContext.topics(in: "check my calendar and my email") == [.calendar, .mail])
    }

    @Test func eventLineNamesTheCalendarAndAccount() {
        var components = DateComponents()
        components.year = 2026; components.month = 10; components.day = 6
        components.hour = 10; components.minute = 0
        let start = Calendar.current.date(from: components)!
        let end = start.addingTimeInterval(30 * 60)

        let line = MacAccountContext.formattedEventLine(
            title: "Standup",
            start: start,
            end: end,
            isAllDay: false,
            calendarName: "Work",
            accountName: "Google"
        )
        #expect(line == "- Tue 6 Oct 10:00–10:30 · Standup (Work, Google)")
    }

    @Test func untitledAllDayEventStillReads() {
        let line = MacAccountContext.formattedEventLine(
            title: nil,
            start: Date(timeIntervalSince1970: 0),
            end: Date(timeIntervalSince1970: 86_400),
            isAllDay: true,
            calendarName: nil,
            accountName: nil
        )
        #expect(line.hasSuffix(", all day · Untitled"))
    }

    @Test func emptyCalendarSaysSo() {
        let block = MacAccountContext.calendarPromptBlock(eventLines: [], lookaheadDays: 7)
        #expect(block.contains("nothing scheduled"))
    }

    @Test func mailOutputBecomesOneLinePerMessage() {
        let raw = "\"Monday, 5 October 2026 at 09:12:00\\tSam <sam@example.com>\\tLunch?\\tunread\\nSunday, 4 October 2026 at 18:00:00\\tGitHub\\tYour build passed\\tread\\n\""
        let block = MacAccountContext.mailPromptBlock(rawOutput: raw)
        #expect(block.contains("- Monday, 5 October 2026 at 09:12:00 · from Sam <sam@example.com> · \"Lunch?\" · unread"))
        #expect(block.contains("· from GitHub · \"Your build passed\" · read"))
        #expect(block.contains("never send or delete"))
    }

    @Test func emptyInboxSaysSo() {
        #expect(MacAccountContext.mailPromptBlock(rawOutput: "\"\"").contains("the inbox is empty"))
    }

    @Test func remindersQuestionsReadReminders() {
        #expect(MacAccountContext.topics(in: "Review my overdue “Invite guests for Dai” reminder") == [.reminders])
        #expect(MacAccountContext.topics(in: "what's on my to-do list") == [.reminders])
        #expect(MacAccountContext.topics(in: "what's on today") == [.calendar])
    }

    @Test func remindersBlockPutsOverdueFirstWithListAndNotes() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let block = MacAccountContext.remindersPromptBlock([
            .init(title: "Buy flowers", list: "Home", due: nil),
            .init(title: "Book venue", list: "Dai", due: now.addingTimeInterval(86_400)),
            .init(title: "Invite guests for Dai", list: "Dai", due: now.addingTimeInterval(-60 * 86_400),
                  notes: "Ana, Sam\nand the cousins", priority: 1)
        ], now: now)
        let lines = block.split(separator: "\n").map(String.init)
        #expect(lines[1].hasPrefix("- Invite guests for Dai [list: Dai] · overdue since "))
        #expect(lines[1].hasSuffix("priority 1 · notes: Ana, Sam and the cousins"))
        #expect(lines[2].hasPrefix("- Book venue [list: Dai] · due "))
        #expect(lines[3] == "- Buy flowers [list: Home]")
        #expect(MacAccountContext.remindersPromptBlock([], now: now).contains("- no open reminders."))
    }
}


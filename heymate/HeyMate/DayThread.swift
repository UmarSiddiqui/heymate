//
//  DayThread.swift
//  HeyMate
//
//  Everything you and HeyMate have said, as one thread split into days.
//  Chats still exist underneath (the model reads one at a time); this puts
//  their messages back in the order they happened. Plain values, no window.
//

import Foundation

/// One moment in the day: what you said and what HeyMate said back, or
/// something HeyMate said on its own.
nonisolated struct DayEntry: Equatable, Identifiable {
    let chatID: UUID
    var you: ChatMessage?
    var me: ChatMessage?

    var id: UUID { you?.id ?? me?.id ?? chatID }
    var date: Date { you?.createdAt ?? me?.createdAt ?? .distantPast }
    var messageIDs: [UUID] { [you?.id, me?.id].compactMap { $0 } }
}

nonisolated struct DaySection: Equatable, Identifiable {
    /// Midnight at the start of the day.
    let id: Date
    var entries: [DayEntry]
}

nonisolated enum DayThread {
    static func entries(in sessions: [ChatSession], calendar: Calendar = .current) -> [DayEntry] {
        var seen = Set<UUID>()
        var entries: [DayEntry] = []
        for session in sessions where seen.insert(session.id).inserted {
            var open: DayEntry?
            for message in session.messages {
                if message.role == .user {
                    if let open { entries.append(open) }
                    open = DayEntry(chatID: session.id, you: message, me: nil)
                } else if var pair = open, message.taskRunID == nil,
                          calendar.isDate(message.createdAt, inSameDayAs: pair.date) {
                    pair.me = message
                    entries.append(pair)
                    open = nil
                } else {
                    // A job reporting back, or a second thought: its own moment.
                    if let open { entries.append(open) }
                    open = nil
                    entries.append(DayEntry(chatID: session.id, you: nil, me: message))
                }
            }
            if let open { entries.append(open) }
        }
        // Swift's sort is not promised to be stable, and imported messages
        // can share a timestamp.
        return entries.enumerated()
            .sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }
            .map(\.element)
    }

    static func days(_ entries: [DayEntry], calendar: Calendar = .current) -> [DaySection] {
        var days: [DaySection] = []
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            if days.last?.id == day { days[days.count - 1].entries.append(entry) }
            else { days.append(DaySection(id: day, entries: [entry])) }
        }
        return days
    }

    /// "wednesday" within the last week, "december 14" before that, with
    /// the year once it isn't this one.
    static func title(_ day: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: now)).day ?? 0
        let style: Date.FormatStyle
        if (0..<7).contains(age) { style = Date.FormatStyle().weekday(.wide) }
        else if calendar.isDate(day, equalTo: now, toGranularity: .year) { style = Date.FormatStyle().month(.wide).day() }
        else { style = Date.FormatStyle().month(.wide).day().year() }
        var localized = style.locale(locale)
        localized.calendar = calendar
        localized.timeZone = calendar.timeZone
        return day.formatted(localized).lowercased(with: locale)
    }

    static func tabTitle(_ day: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        calendar.isDate(day, inSameDayAs: now) ? "today" : title(day, now: now, calendar: calendar, locale: locale)
    }

    /// Entries where you or HeyMate said it.
    @MainActor
    static func matching(_ query: String, in entries: [DayEntry]) -> [DayEntry] {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            [entry.you.map { yourWords($0).body }, entry.me.map { NotchWords.readable($0.visibleText) }]
                .contains { $0?.localizedStandardContains(words) == true }
        }
    }

    /// Your message without the file paths HeyMate was given.
    @MainActor
    static func yourWords(_ message: ChatMessage) -> (body: String, files: [String]) {
        let shown = MateChatDocuments.display(message.visibleText)
        return (shown.body, (message.attachmentNames ?? []) + shown.names)
    }

    /// The part of a long reply around the first match, for search results.
    static func excerpt(_ text: String, around query: String, limit: Int = 260) -> String {
        guard text.count > limit, let match = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return text.count > limit ? text.prefix(limit).trimmingCharacters(in: .whitespacesAndNewlines) + "…" : text
        }
        let start = text.index(match.lowerBound, offsetBy: -limit / 3, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(start, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
        return (start > text.startIndex ? "…" : "") + text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            + (end < text.endIndex ? "…" : "")
    }

    /// A reply that draws or shows code is made for the dark
    /// chat, so it sits on a black sheet instead of straight on the paper.
    static func needsDarkSheet(_ reply: String) -> Bool {
        reply.contains("```")
    }

    /// The words of an answer and the drawings that go with them, so the words
    /// can come first. Empty when the drawing already says all of it.
    static func answer(_ reply: String) -> (words: String, drawings: [ChatReel]) {
        let drawings = ChatMarkdownParser.segments(from: reply).compactMap { segment -> ChatReel? in
            guard case .reel(let source) = segment else { return nil }
            let reel = ChatReelParser.parse(source)
            return reel.isEmpty ? nil : reel
        }
        guard !drawings.isEmpty else { return (reply, []) }
        let words = ChatReelParser.liftingReels(from: reply)
        let isDrawn = drawings.contains { reel in
            reel.verdict.map { [$0.title, $0.sub].compactMap { $0 }.joined(separator: ". ") } == words
        }
        return (isDrawn ? "" : words, drawings)
    }

    /// The answer is what you came for: said big when it is short, and never
    /// smaller than comfortable reading.
    static func answerSize(_ text: String, isNewest: Bool) -> CGFloat {
        // A list or several paragraphs is read, not glanced at.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).contains("\n") else { return 17 }
        switch text.count {
        case ..<110: return isNewest ? 27 : 22
        case ..<220: return isNewest ? 21 : 19
        default: return 17
        }
    }
}

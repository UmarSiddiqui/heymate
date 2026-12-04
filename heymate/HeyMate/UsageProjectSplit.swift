//
//  UsageProjectSplit.swift
//  HeyMate
//
//  Which folders used the most tokens, from the session logs Codex and
//  Claude Code keep on this Mac. Nothing is sent anywhere and nothing needs a
//  sign-in: Codex writes ~/.codex/sessions/**/*.jsonl and Claude Code writes
//  ~/.claude/projects/*/*.jsonl, each with the folder a session ran in and
//  its token counts.
//

import Foundation

nonisolated enum UsageSplitRange: String, CaseIterable, Identifiable, Sendable {
    case today, week, month
    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "Today"
        case .week: return "Week"
        case .month: return "Month"
        }
    }

    /// The first day counted, at local midnight.
    func start(now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .today: return today
        case .week: return calendar.date(byAdding: .day, value: -6, to: today) ?? today
        case .month: return calendar.date(byAdding: .day, value: -29, to: today) ?? today
        }
    }
}

nonisolated struct UsageProjectShare: Equatable, Identifiable, Sendable {
    let name: String
    let tokens: Int
    let percent: Int
    /// How many folders the "Other" row stands for; 0 for a real folder.
    let otherCount: Int
    var id: String { otherCount > 0 ? "\u{0}other" : name }
}

/// Tokens per folder per day, as read from logs.
nonisolated struct UsageProjectTally: Equatable, Sendable {
    /// Day (local midnight) → folder → tokens.
    var days: [Date: [String: Int]] = [:]

    mutating func add(_ tokens: Int, project: String, day: Date) {
        guard tokens > 0 else { return }
        days[day, default: [:]][project, default: 0] += tokens
    }

    mutating func merge(_ other: UsageProjectTally) {
        for (day, projects) in other.days {
            for (project, tokens) in projects { days[day, default: [:]][project, default: 0] += tokens }
        }
    }

    /// The top folders for a range, biggest first, the rest folded into "Other".
    func shares(_ range: UsageSplitRange, now: Date, limit: Int = 4, calendar: Calendar = .current) -> [UsageProjectShare] {
        let start = range.start(now: now, calendar: calendar)
        var totals: [String: Int] = [:]
        for (day, projects) in days where day >= start {
            for (project, tokens) in projects { totals[project, default: 0] += tokens }
        }
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        let sorted = totals.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        func percent(_ tokens: Int) -> Int { Int((Double(tokens) * 100 / Double(sum)).rounded()) }
        // Show a fifth folder instead of an "Other" row that holds just one.
        let shown = sorted.count <= limit + 1 ? sorted : Array(sorted.prefix(limit))
        var rows = shown.map { UsageProjectShare(name: $0.key, tokens: $0.value, percent: percent($0.value), otherCount: 0) }
        let rest = sorted.dropFirst(shown.count)
        if !rest.isEmpty {
            let tokens = rest.reduce(0) { $0 + $1.value }
            rows.append(UsageProjectShare(name: "Other", tokens: tokens, percent: percent(tokens), otherCount: rest.count))
        }
        return rows
    }
}

nonisolated enum UsageProjectLogParser {
    /// A short name for the folder a session ran in.
    static func projectName(cwd: String, home: String = NSHomeDirectory()) -> String {
        let trimmed = cwd.hasSuffix("/") && cwd.count > 1 ? String(cwd.dropLast()) : cwd
        if trimmed.isEmpty || trimmed == home { return "Home" }
        return (trimmed as NSString).lastPathComponent
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let iso = ISO8601DateFormatter()

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return isoFractional.date(from: text) ?? iso.date(from: text)
    }

    /// Codex: the session's folder comes from session_meta; tokens are the
    /// growth of total_token_usage between token_count events, so a repeated
    /// event never counts twice.
    static func codex(lines: some Sequence<Substring>, since: Date, calendar: Calendar = .current) -> UsageProjectTally {
        var tally = UsageProjectTally()
        var project: String?
        var lastTotal = 0
        for line in lines {
            if project == nil, line.contains("\"session_meta\""),
               let object = json(line), let payload = object["payload"] as? [String: Any],
               let cwd = payload["cwd"] as? String {
                project = projectName(cwd: cwd)
                continue
            }
            guard line.contains("\"token_count\""), let object = json(line),
                  let payload = object["payload"] as? [String: Any],
                  let info = payload["info"] as? [String: Any],
                  let total = (info["total_token_usage"] as? [String: Any])?["total_tokens"] as? Int else { continue }
            let grew = total - lastTotal
            lastTotal = max(lastTotal, total)
            guard grew > 0, let when = date(object["timestamp"]), when >= since else { continue }
            tally.add(grew, project: project ?? "Unknown", day: calendar.startOfDay(for: when))
        }
        return tally
    }

    /// Claude Code: every assistant line carries usage; a streamed message is
    /// written more than once under one message id, so count each id once.
    static func claude(lines: some Sequence<Substring>, since: Date, calendar: Calendar = .current) -> UsageProjectTally {
        var tally = UsageProjectTally()
        var seen = Set<String>()
        for line in lines {
            guard line.contains("\"usage\""), let object = json(line),
                  let message = object["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any],
                  let when = date(object["timestamp"]), when >= since else { continue }
            if let id = message["id"] as? String, !seen.insert(id).inserted { continue }
            let tokens = claudeTokens(usage)
            let cwd = object["cwd"] as? String ?? ""
            tally.add(tokens, project: projectName(cwd: cwd), day: calendar.startOfDay(for: when))
        }
        return tally
    }

    static func claudeTokens(_ usage: [String: Any]) -> Int {
        let keys = ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
        func sum(_ fields: [String: Any]) -> Int { keys.reduce(0) { $0 + (fields[$1] as? Int ?? 0) } }
        let top = sum(usage)
        if top > 0 { return top }
        // Newer logs put the counts in iterations and leave the top at zero.
        return (usage["iterations"] as? [[String: Any]] ?? []).reduce(0) { $0 + sum($1) }
    }

    private static func json(_ line: Substring) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// Reads the logs off the main thread and remembers each file's tally until
/// it changes, so reopening the card only reads what grew.
actor UsageProjectSplitReader {
    static let shared = UsageProjectSplitReader()

    enum Source: Sendable { case codex, claude }

    private struct FileKey: Hashable { let path: String; let size: Int; let modified: Date }
    private var cache: [String: (key: FileKey, tally: UsageProjectTally)] = [:]
    private var lastDay: Date?

    /// Files bigger than this are skipped: a runaway log should not stall the card.
    private static let maxFileBytes = 512 * 1024 * 1024

    func tally(_ source: Source, now: Date = Date()) -> UsageProjectTally {
        let calendar = Calendar.current
        let since = UsageSplitRange.month.start(now: now, calendar: calendar)
        // A new day moves the month's start; drop tallies counted from the old one.
        if lastDay != calendar.startOfDay(for: now) {
            cache = [:]
            lastDay = calendar.startOfDay(for: now)
        }
        var total = UsageProjectTally()
        var live = Set<String>()
        for url in files(source, since: since) {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize, size <= Self.maxFileBytes,
                  let modified = values.contentModificationDate else { continue }
            let key = FileKey(path: url.path, size: size, modified: modified)
            live.insert(url.path)
            if let cached = cache[url.path], cached.key == key {
                total.merge(cached.tally)
                continue
            }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
            let tally = source == .codex
                ? UsageProjectLogParser.codex(lines: lines, since: since, calendar: calendar)
                : UsageProjectLogParser.claude(lines: lines, since: since, calendar: calendar)
            cache[url.path] = (key, tally)
            total.merge(tally)
        }
        cache = cache.filter { live.contains($0.key) }
        return total
    }

    private func files(_ source: Source, since: Date) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root: URL
        switch source {
        case .codex:
            let env = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            root = (env ?? home.appendingPathComponent(".codex")).appendingPathComponent("sessions")
        case .claude:
            root = home.appendingPathComponent(".claude/projects")
        }
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var found: [URL] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            // A file last written before the month began holds nothing to count.
            guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  modified >= since else { continue }
            found.append(url)
        }
        return found
    }
}

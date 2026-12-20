//
//  ChatReel.swift
//  HeyMate
//
//  The reel: how HeyMate answers in chat. A taped sketch note holds the
//  verdict, a hand-drawn dashed line runs down the reply, and each stop on it
//  is a real photo (or a sketch) with a few words of ink. The prose answer
//  still exists, folded under the reel (see `ChatMarkdownText`).
//
//  The model writes one ```reel block of JSON lines, one object per line,
//  each named by its first key (see `CompanionPrompts.reelContract`):
//
//    {"verdict":"Go with Route A","sub":"fly south · 7 nights","stamp":"7","stampSub":"nights"}
//    {"runnerUp":"Route B","sub":"rail + Ninh Bình","ask":"draw route B as a reel"}
//    {"stop":"Hanoi","badge":"21 Mar","tag":"2 nights","photo":"Hoan Kiem Lake","ink":["lake, lunch, nap"],"caption":"land 07:10","detail":"…"}
//    {"link":"car · 3h to the port","icon":"car"}
//    {"branch":"Mỹ Sơn day trip","photo":"My Son sanctuary"}
//    {"bars":"weight","rows":[["Bose","235 g",0.6,true],["Max","385 g",1]]}
//    {"note":"move it to brighter light"}
//    {"next":"Check March flights","ask":"check March 2027 flights Hanoi to Huế"}
//
//  Lines that don't parse are skipped, so a reel builds up line by line while
//  it streams in, and a malformed line never hides the rest.
//

import Foundation

nonisolated struct ChatReel: Equatable {

    struct Verdict: Equatable {
        var title: String
        var sub: String?
        var stamp: String?
        var stampSub: String?
    }

    struct RunnerUp: Equatable {
        var title: String
        var sub: String?
        var ask: String?
    }

    struct Stop: Equatable {
        var title: String
        var badge: String?
        var tag: String?
        /// What to search for a real photo of. Nil draws `sketch` instead.
        var photo: String?
        /// A sketch icon name (see `ChatReelSketch`), for a stop with no photo.
        var sketch: String?
        /// Up to two short labels of ink on the photo or sketch.
        var ink: [String]
        var caption: String?
        /// One line shown when the stop is tapped.
        var detail: String?
        var branches: [Branch]
    }

    struct Branch: Equatable {
        var text: String
        var photo: String?
        var sketch: String?
    }

    struct Link: Equatable {
        var text: String
        var icon: String?
    }

    struct BarRow: Equatable {
        var label: String
        var value: String
        /// 0...1, the bar's length.
        var amount: Double
        var isBest: Bool
    }

    struct Bars: Equatable {
        var title: String
        var rows: [BarRow]
    }

    struct Next: Equatable {
        var label: String
        var ask: String
    }

    enum Item: Equatable {
        case stop(Stop)
        case link(Link)
        case bars(Bars)
        case note(String)
    }

    var verdict: Verdict?
    var runnerUp: RunnerUp?
    var items: [Item] = []
    var next: [Next] = []

    /// Nothing worth drawing yet (mid-stream, or a block that didn't parse).
    var isEmpty: Bool { verdict == nil && items.isEmpty }

    static let maxInk = 2
    static let maxNext = 3
}

// MARK: - Parsing

nonisolated enum ChatReelParser {

    static let fenceLanguages: Set<String> = ["reel", "heymate-reel"]

    /// The first reel in a reply that has something to draw.
    static func firstReel(in text: String) -> ChatReel? {
        guard text.contains("```") else { return nil }
        for case .reel(let source) in ChatMarkdownParser.segments(from: text) {
            let reel = parse(source)
            if !reel.isEmpty { return reel }
        }
        return nil
    }

    /// The reply without its reel blocks, and what to say when nothing else
    /// is left. A reel is drawn in the chat and never read aloud; if the
    /// model wrote only a reel, its verdict is spoken instead.
    static func liftingReels(from text: String) -> String {
        guard text.contains("```") else { return text }
        let pattern = #"```[ \t]*(?:reel|heymate-reel)[ \t]*\n([\s\S]*?)(?:```|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)
        guard !matches.isEmpty else { return text }
        var verdict: String?
        for match in matches {
            guard verdict == nil, let body = Range(match.range(at: 1), in: text) else { continue }
            if let found = parse(String(text[body])).verdict {
                verdict = [found.title, found.sub].compactMap { $0 }.joined(separator: ". ")
            }
        }
        let rest = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? (verdict ?? "") : rest
    }

    static func parse(_ source: String) -> ChatReel {
        var reel = ChatReel()
        var objects = source
            .components(separatedBy: "\n")
            .compactMap { object(from: $0) }
        if objects.isEmpty, let whole = wholeBody(source) { objects = whole }
        for object in objects { apply(object, to: &reel) }
        return reel
    }

    private static func object(from line: String) -> [String: Any]? {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix(",") { trimmed.removeLast() }
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
              let data = trimmed.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// A model that pretty-prints a JSON array instead of writing lines.
    private static func wholeBody(_ source: String) -> [[String: Any]]? {
        guard let data = source.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let array = value as? [[String: Any]] { return array }
        if let object = value as? [String: Any] {
            if let items = object["items"] as? [[String: Any]] { return [object] + items }
            return [object]
        }
        return nil
    }

    private static func apply(_ object: [String: Any], to reel: inout ChatReel) {
        if let title = text(object["verdict"]) {
            reel.verdict = .init(title: title, sub: text(object["sub"]),
                                 stamp: text(object["stamp"]), stampSub: text(object["stampSub"]))
            // A model that folds its one stop into the verdict line keeps it.
            if object["stop"] != nil {
                var stop = object
                stop.removeValue(forKey: "verdict")
                stop.removeValue(forKey: "sub")
                apply(stop, to: &reel)
            }
        } else if let title = text(object["runnerUp"]) {
            reel.runnerUp = .init(title: title, sub: text(object["sub"]), ask: text(object["ask"]))
        } else if let title = text(object["stop"]) {
            reel.items.append(.stop(.init(
                title: title,
                badge: text(object["badge"]),
                tag: text(object["tag"]),
                photo: text(object["photo"]),
                sketch: text(object["sketch"]),
                ink: Array(strings(object["ink"]).prefix(ChatReel.maxInk)),
                caption: text(object["caption"]),
                detail: text(object["detail"]),
                branches: [])))
        } else if let title = text(object["branch"]) {
            let branch = ChatReel.Branch(text: title, photo: text(object["photo"]), sketch: text(object["sketch"]))
            if let index = reel.items.lastIndex(where: { if case .stop = $0 { return true } else { return false } }),
               case .stop(var stop) = reel.items[index] {
                stop.branches.append(branch)
                reel.items[index] = .stop(stop)
            }
        } else if let title = text(object["link"]) {
            reel.items.append(.link(.init(text: title, icon: text(object["icon"]))))
        } else if let title = text(object["bars"]) {
            let rows = (object["rows"] as? [Any] ?? []).compactMap(barRow)
            if !rows.isEmpty { reel.items.append(.bars(.init(title: title, rows: rows))) }
        } else if let note = text(object["note"]) {
            reel.items.append(.note(note))
        } else if let label = text(object["next"]), reel.next.count < ChatReel.maxNext {
            reel.next.append(.init(label: label, ask: text(object["ask"]) ?? label))
        }
    }

    private static func barRow(_ value: Any) -> ChatReel.BarRow? {
        if let row = value as? [Any], row.count >= 2, let label = text(row[0]) {
            let amount = row.count > 2 ? number(row[2]) : nil
            let best = row.count > 3 ? (row[3] as? Bool ?? false) : false
            return .init(label: label, value: text(row[1]) ?? "", amount: clamp(amount ?? 1), isBest: best)
        }
        if let row = value as? [String: Any], let label = text(row["label"]) {
            return .init(label: label, value: text(row["value"]) ?? "",
                         amount: clamp(number(row["amount"]) ?? 1), isBest: row["best"] as? Bool ?? false)
        }
        return nil
    }

    private static func text(_ value: Any?) -> String? {
        let string: String?
        switch value {
        case let value as String: string = value
        case let value as NSNumber: string = value.stringValue
        default: string = nil
        }
        let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func strings(_ value: Any?) -> [String] {
        if let list = value as? [Any] { return list.compactMap { text($0) } }
        return text(value).map { [$0] } ?? []
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }

    private static func clamp(_ value: Double) -> Double { min(max(value, 0.05), 1) }
}

// MARK: - As words

nonisolated enum ChatReelPlainText {

    /// The reel as markdown, for copying and for anything that can't draw it.
    static func markdown(for source: String) -> String {
        let reel = ChatReelParser.parse(source)
        var lines: [String] = []
        if let verdict = reel.verdict {
            lines.append("**\(verdict.title)**" + (verdict.sub.map { ": \($0)" } ?? ""))
        }
        if let runnerUp = reel.runnerUp {
            lines.append("Runner-up: \(runnerUp.title)" + (runnerUp.sub.map { ", \($0)" } ?? ""))
        }
        for item in reel.items {
            switch item {
            case .stop(let stop):
                var line = "- " + [stop.badge, stop.title].compactMap { $0 }.joined(separator: " · ")
                if let tag = stop.tag { line += " (\(tag))" }
                let words = ([stop.caption] + stop.ink.map { Optional($0) } + [stop.detail]).compactMap { $0 }
                if !words.isEmpty { line += ": " + words.joined(separator: "; ") }
                lines.append(line)
                for branch in stop.branches { lines.append("  - \(branch.text)") }
            case .link(let link):
                lines.append("  → \(link.text)")
            case .bars(let bars):
                lines.append("- \(bars.title): " + bars.rows.map { "\($0.label) \($0.value)" }.joined(separator: " vs "))
            case .note(let note):
                lines.append("> \(note)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

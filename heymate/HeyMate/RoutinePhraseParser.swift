//
//  RoutinePhraseParser.swift
//  HeyMate
//
//  Turns a short instruction into a routine on a mate the caller already chose.
//

import Foundation

nonisolated enum RoutinePhraseParser {
    static let invalidScheduleMessage = "Say when it should run, like every weekday at 8, every Monday, or every 30 minutes."

    static func refersToPreviousTask(_ task: String) -> Bool {
        let phrase = task.lowercased().replacingOccurrences(of: #"^please\s+"#, with: "", options: .regularExpression)
        return ["repeat this", "repeat that", "repeat it", "do this", "do that", "do it", "run this", "run that", "run it"].contains(phrase)
    }

    static func scheduleOnly(_ input: String) -> RoutineSchedule? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).map { character in
            let value = "٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹".contains(character) ? character.wholeNumberValue : nil
            return value.map(String.init) ?? String(character)
        }.joined()
        if let minute = firstMatch(#":(\d{2})(?!\d)"#, in: text), (Int(minute.capture) ?? 60) > 59 { return nil }
        if let detected = detectSchedule(in: text), detected.range == text.startIndex..<text.endIndex {
            return detected.schedule
        }
        return arabicSchedule(in: text) ?? spanishSchedule(in: text)
    }

    private static let spanishDays = ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"]

    static func spanishInstruction(for schedule: RoutineSchedule) -> String {
        func clock(_ hour: Int, _ minute: Int) -> String {
            "\(hour):\(minute < 10 ? "0" : "")\(minute)"
        }
        switch schedule {
        case .daily(let hour, let minute): return "cada día a las \(clock(hour, minute))"
        case .weekdays(let hour, let minute): return "de lunes a viernes a las \(clock(hour, minute))"
        case .weekly(let weekday, let hour, let minute):
            return "cada \(spanishDays[min(7, max(1, weekday)) - 1]) a las \(clock(hour, minute))"
        case .everyHours(let hours): return hours <= 1 ? "cada hora" : "cada \(hours) horas"
        case .everyMinutes(let minutes): return "cada \(max(RoutineSchedule.minimumMinutes, minutes)) minutos"
        }
    }

    private static func spanishSchedule(in input: String) -> RoutineSchedule? {
        let text = input.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        switch text {
        case "cada hora": return .everyHours(1)
        case "cada media hora": return .everyMinutes(30)
        case "cada manana": return .daily(hour: 8, minute: 0)
        default: break
        }
        if let interval = firstMatch(#"^cada (\d+) (horas?|minutos?)$"#, in: text),
           let count = Int(interval.capture), count > 0 {
            if interval.groups[1].hasPrefix("hora") { return .everyHours(count) }
            return count % 60 == 0 ? .everyHours(count / 60) : .everyMinutes(max(RoutineSchedule.minimumMinutes, count))
        }
        let days = spanishDays.map { $0.folding(options: .diacriticInsensitive, locale: Locale(identifier: "es")) }
        let dayPattern = days.map { $0.hasSuffix("s") ? $0 : $0 + "s?" }.joined(separator: "|")
        let clockPattern = #"(?: a la(?:s)? (\d{1,2})(?::(\d{2}))?\s*([ap]\.?\s*m\.?)?)?"#
        let cadence = #"^(cada dia|todos los dias|a diario|de lunes a viernes|los dias laborables|(?:cada|todos los) (?:"# + dayPattern + "))"
        guard let match = firstMatch(cadence + clockPattern + "$", in: text) else { return nil }
        let suffix = match.groups[3].filter(\.isLetter)
        let clock = PhraseMatch(range: match.range, groups: [match.groups[1], match.groups[2], suffix])
        guard let hour = clock.capture.isEmpty ? 8 : clockHour(clock) else { return nil }
        let minute = clockMinute(clock)
        switch match.capture {
        case "cada dia", "todos los dias", "a diario": return .daily(hour: hour, minute: minute)
        case "de lunes a viernes", "los dias laborables": return .weekdays(hour: hour, minute: minute)
        default:
            let name = match.capture.split(separator: " ").last ?? ""
            return days.firstIndex(where: { name == $0 || name == $0 + "s" })
                .map { .weekly(weekday: $0 + 1, hour: hour, minute: minute) }
        }
    }

    private static let arabicDays = ["الأحد", "الاثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت"]
    private static let arabicDigits = Array("٠١٢٣٤٥٦٧٨٩")

    static func arabicInstruction(for schedule: RoutineSchedule) -> String {
        func digits(_ number: Int) -> String {
            String(String(number).map { character in character.wholeNumberValue.map { arabicDigits[$0] } ?? character })
        }
        func clock(_ hour: Int, _ minute: Int) -> String {
            "\(digits(hour)):\(minute < 10 ? "٠" : "")\(digits(minute))"
        }
        switch schedule {
        case .daily(let hour, let minute): return "كل يوم عند \(clock(hour, minute))"
        case .weekdays(let hour, let minute): return "من الاثنين إلى الجمعة عند \(clock(hour, minute))"
        case .weekly(let weekday, let hour, let minute):
            return "كل \(arabicDays[min(7, max(1, weekday)) - 1]) عند \(clock(hour, minute))"
        case .everyHours(let hours):
            if hours <= 1 { return "كل ساعة" }
            if hours == 2 { return "كل ساعتين" }
            return "كل \(digits(hours)) \((3...10).contains(hours) ? "ساعات" : "ساعة")"
        case .everyMinutes(let minutes): return "كل \(digits(max(RoutineSchedule.minimumMinutes, minutes))) دقيقة"
        }
    }

    private static func arabicSchedule(in input: String) -> RoutineSchedule? {
        let text = input.replacingOccurrences(of: #"[\u0640\u064B-\u065F\u0670]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[أإآ]"#, with: "ا", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if let interval = firstMatch(#"^كل\s+(\d+)\s+(ساعة|ساعات|دقيقة|دقائق)$"#, in: text),
           let count = Int(interval.capture), count > 0 {
            if interval.groups[1].hasPrefix("سا") { return .everyHours(count) }
            return count % 60 == 0 ? .everyHours(count / 60) : .everyMinutes(max(RoutineSchedule.minimumMinutes, count))
        }
        switch text {
        case "كل ساعة": return .everyHours(1)
        case "كل ساعتين": return .everyHours(2)
        case "كل نصف ساعة": return .everyMinutes(30)
        case "كل صباح": return .daily(hour: 8, minute: 0)
        default: break
        }
        let dayNames = arabicDays.map { String($0.dropFirst(2)).replacingOccurrences(of: "أ", with: "ا") }
        let dayPattern = dayNames.joined(separator: "|")
        let clockPattern = #"(?:\s+(?:عند(?:\s+الساعة)?|الساعة)\s+(\d{1,2})(?::(\d{2}))?\s*(صباحا|مساء|ص|م)?)?"#
        guard let match = firstMatch(#"^(كل يوم|يوميا|ايام العمل|من الاثنين الى الجمعة|كل (?:ال)?(?:"# + dayPattern + "))" + clockPattern + "$", in: text) else { return nil }
        let period = match.groups[3]
        let suffix = period.isEmpty ? "" : (period.hasPrefix("ص") ? "am" : "pm")
        let clock = PhraseMatch(range: match.range, groups: [match.groups[1], match.groups[2], suffix])
        let hour = clock.capture.isEmpty ? 8 : clockHour(clock)
        guard let hour, (Int(match.groups[2]) ?? 0) <= 59 else { return nil }
        let minute = clockMinute(clock)
        switch match.capture {
        case "كل يوم", "يوميا": return .daily(hour: hour, minute: minute)
        case "ايام العمل", "من الاثنين الى الجمعة": return .weekdays(hour: hour, minute: minute)
        default:
            let day = match.capture.dropFirst(3)
            let name = day.hasPrefix("ال") ? day.dropFirst(2) : day
            return dayNames.firstIndex(of: String(name)).map { .weekly(weekday: $0 + 1, hour: hour, minute: minute) }
        }
    }

    static func parse(
        _ text: String,
        mateID: UUID,
        now: Date,
        calendar: Calendar
    ) -> MateRoutine? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("?") else { return nil }
        guard let detected = detectSchedule(in: trimmed) else { return nil }
        let task = taskText(in: trimmed, removing: detected.range)
        let schedule = detected.schedule
        return MateRoutine(
            id: UUID(),
            mateID: mateID,
            task: task.isEmpty ? "Check in" : task,
            enabled: true,
            schedule: schedule,
            nextRunAt: schedule.advance(from: now, now: now, calendar: calendar),
            lastRunAt: nil,
            lastStatusMessage: nil,
            consecutiveFailures: 0,
            pausedReason: nil
        )
    }

    private struct DetectedSchedule {
        let schedule: RoutineSchedule
        let range: Range<String.Index>
    }

    private static func detectSchedule(in text: String) -> DetectedSchedule? {
        if let range = text.range(of: #"every\s+hour\b"#, options: [.regularExpression, .caseInsensitive]) {
            return DetectedSchedule(schedule: .everyHours(1), range: range)
        }
        if let range = text.range(of: #"every\s+few\s+hours"#, options: [.regularExpression, .caseInsensitive]) {
            return DetectedSchedule(schedule: .everyHours(3), range: range)
        }
        if let match = firstMatch(#"every\s+(\d+)\s+hours?"#, in: text),
           let hours = Int(match.capture), hours >= 1 {
            return DetectedSchedule(schedule: .everyHours(hours), range: match.range)
        }
        if let range = text.range(of: #"every\s+half\s+(?:an\s+)?hour"#, options: [.regularExpression, .caseInsensitive]) {
            return DetectedSchedule(schedule: .everyMinutes(30), range: range)
        }
        if let match = firstMatch(#"every\s+(\d+)\s+min(?:ute)?s?"#, in: text),
           let minutes = Int(match.capture), minutes >= 1 {
            // Whole hours stay hourly so older builds keep reading them.
            let schedule: RoutineSchedule = minutes % 60 == 0
                ? .everyHours(minutes / 60)
                : .everyMinutes(max(RoutineSchedule.minimumMinutes, minutes))
            return DetectedSchedule(schedule: schedule, range: match.range)
        }
        let clockTail = #"(?:\s+mornings?)?(?:\s+at\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?)?"#
        if let match = firstMatch(#"(?:every\s+weekday|(?:on\s+)?weekdays)"# + clockTail, in: text) {
            let hour = match.groups.first?.isEmpty == false ? clockHour(match) : 8
            if let hour {
                return DetectedSchedule(
                    schedule: .weekdays(hour: hour, minute: clockMinute(match)), range: match.range
                )
            }
        }
        let dayNames = RoutineSchedule.weekdayNames.map { $0.lowercased() }.joined(separator: "|")
        if let match = firstMatch(#"every\s+("# + dayNames + #")s?"# + clockTail, in: text),
           let weekday = RoutineSchedule.weekdayNames.firstIndex(where: { $0.lowercased() == match.capture.lowercased() }) {
            let clock = PhraseMatch(range: match.range, groups: Array(match.groups.dropFirst()))
            let hour = clock.groups.first?.isEmpty == false ? clockHour(clock) : 8
            if let hour {
                return DetectedSchedule(
                    schedule: .weekly(weekday: weekday + 1, hour: hour, minute: clockMinute(clock)),
                    range: match.range
                )
            }
        }
        if let range = text.range(of: #"every\s+morning"#, options: [.regularExpression, .caseInsensitive]) {
            return DetectedSchedule(schedule: .daily(hour: 8, minute: 0), range: range)
        }
        if let match = firstMatch(#"daily\s+at\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?"#, in: text),
           let hour = clockHour(match) {
            return DetectedSchedule(
                schedule: .daily(hour: hour, minute: clockMinute(match)),
                range: match.range
            )
        }
        return nil
    }

    private struct PhraseMatch {
        let range: Range<String.Index>
        let groups: [String]
        var capture: String { groups.first ?? "" }
    }

    private static func firstMatch(_ pattern: String, in text: String) -> PhraseMatch? {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let full = NSRange(text.startIndex..., in: text)
        guard let match = expression.firstMatch(in: text, range: full),
              let range = Range(match.range, in: text) else { return nil }
        var groups: [String] = []
        if match.numberOfRanges > 1 {
            for index in 1..<match.numberOfRanges {
                if let groupRange = Range(match.range(at: index), in: text) {
                    groups.append(String(text[groupRange]))
                } else {
                    groups.append("")
                }
            }
        }
        return PhraseMatch(range: range, groups: groups)
    }

    private static func clockHour(_ match: PhraseMatch) -> Int? {
        guard let raw = Int(match.groups.first ?? "") else { return nil }
        let suffix = match.groups.count >= 3 ? match.groups[2].lowercased() : ""
        switch suffix {
        case "am":
            guard (1...12).contains(raw) else { return nil }
            return raw == 12 ? 0 : raw
        case "pm":
            guard (1...12).contains(raw) else { return nil }
            return raw == 12 ? 12 : raw + 12
        default:
            guard (0...23).contains(raw) else { return nil }
            return raw
        }
    }

    private static func clockMinute(_ match: PhraseMatch) -> Int {
        guard match.groups.count >= 2, let minute = Int(match.groups[1]) else { return 0 }
        return min(59, max(0, minute))
    }

    private static func taskText(in text: String, removing range: Range<String.Index>) -> String {
        var remainder = text
        remainder.removeSubrange(range)
        let trimmed = remainder.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        )
        return trimmed.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }
}

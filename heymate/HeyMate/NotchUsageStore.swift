// Provider response mappings adapted from vinzdg/codenotch (MIT, copyright 2026 Vinz).
// See Codenotch-LICENSE.txt. Credentials stay local and go only to their owning provider.
import Foundation
import Combine
import Security
import SQLite3

/// A usage source the user added themselves: any HTTPS (or localhost) JSON endpoint.
/// The token lives in the Keychain, never in preferences.
nonisolated struct NotchCustomProviderSpec: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var url: String
    var glyph: String = "generic"
    var headerName: String = "Authorization"
    /// Dot path to a 0–100 number, e.g. `data.usage.percent`. Or leave empty and use used/limit.
    var percentPath: String = ""
    var usedPath: String = ""
    var limitPath: String = ""
    var resetPath: String = ""

    var endpoint: URL? {
        guard let components = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), let host = components.host?.lowercased(),
              components.user == nil, components.password == nil else { return nil }
        let local = host == "localhost" || host == "127.0.0.1" || host == "::1"
        guard scheme == "https" || (scheme == "http" && local) else { return nil }
        return components.url
    }
    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && endpoint != nil
            && (!percentPath.isEmpty || (!usedPath.isEmpty && !limitPath.isEmpty))
    }
}

nonisolated enum NotchCustomProviderRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var specs: [String: NotchCustomProviderSpec] = [:]
    static func set(_ list: [NotchCustomProviderSpec]) {
        lock.lock(); defer { lock.unlock() }
        specs = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }
    static func spec(_ id: String) -> NotchCustomProviderSpec? {
        lock.lock(); defer { lock.unlock() }
        return specs[id]
    }
}

nonisolated struct NotchUsageProvider: Hashable, Identifiable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    static let codex = NotchUsageProvider(rawValue: "codex")
    static let claude = NotchUsageProvider(rawValue: "claude")
    static let cursor = NotchUsageProvider(rawValue: "cursor")
    /// The providers HeyMate reads natively. Custom ones come from the store.
    static var allCases: [NotchUsageProvider] { [.codex, .claude, .cursor] + NotchProviderCapability.additional.map { .init(rawValue: $0.id) } }
    var id: String { rawValue }
    var isBuiltIn: Bool { Self.allCases.contains(self) }
    var spec: NotchCustomProviderSpec? { NotchCustomProviderRegistry.spec(rawValue) }
    var name: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        // Cursor was renamed Grok Build; it still reads the Cursor app data.
        case .cursor: return "Grok Build"
        default: return capability?.name ?? spec?.name ?? "Custom"
        }
    }
    var initials: String {
        switch self {
        case .codex: return "CX"
        case .claude: return "CL"
        case .cursor: return "GB"
        default: return String(name.prefix(2)).uppercased()
        }
    }
    var glyphKey: String {
        switch self {
        case .codex: return "openai"
        case .claude: return "claude"
        case .cursor: return "cursor"
        default: return capability?.glyph ?? spec?.glyph ?? "generic"
        }
    }
}

nonisolated struct NotchUsageWindow: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let title: String
    let usedPercent: Double?
    let resetsAt: Date?
    var valueText: String? = nil
    var fidelity: CNFidelity? = nil
    var group: String? = nil
    var duration: TimeInterval? = nil
    var fraction: Double? { usedPercent.map { min(1, max(0, $0 / 100)) } }
    var reportedReset: Date? { NotchUsageResetText.validDate(resetsAt) }
    func hasReset(at date: Date) -> Bool { reportedReset.map { $0 <= date } ?? false }
    func headline(remaining: Bool = false) -> String {
        let qualifier = fidelity == .derived ? "~" : ""
        if let percent = usedPercent {
            let halves = CNPercent.halves(for: percent / 100)
            return "\(qualifier)\(remaining ? halves.left : halves.used)%"
        }
        return qualifier + (valueText ?? "Unavailable")
    }
    func displayTitle(bundle: Bundle = .main) -> String {
        let codexWindow = id.hasSuffix("primary_window") || id.hasSuffix("secondary_window")
        let windowTitle = duration.flatMap { seconds in
            codexWindow && (1...31_622_400).contains(seconds) ? NotchUsageParser.codexTitle(seconds, bundle: bundle) : nil
        }
        if let group, title.hasPrefix(group + " · ") {
            let label = id.hasPrefix("review_") ? SetupLocalization.text(group, bundle: bundle) : group
            let window = windowTitle
                ?? SetupLocalization.text(String(title.dropFirst(group.count + 3)), bundle: bundle)
            return SetupLocalization.format("%@ · %@", bundle: bundle, label, window)
        }
        return windowTitle ?? SetupLocalization.text(title, bundle: bundle)
    }

    func detail(remaining: Bool = false, bundle: Bundle = .main) -> String {
        guard let usedPercent else {
            return (fidelity == .derived ? "~" : "") + (valueText ?? SetupLocalization.text("Unavailable", bundle: bundle))
        }
        let halves = CNPercent.halves(for: usedPercent / 100)
        let value = remaining ? halves.left : halves.used
        let digits = value.drop(while: { $0 == "<" || $0 == ">" })
        let amount = Double(digits).map {
            ($0 / 100).formatted(.percent.grouping(.never).precision(.fractionLength(0...1))
                .locale(SetupLocalization.locale(bundle: bundle)))
        } ?? String(digits) + "%"
        let prefix = (fidelity == .derived ? "~" : "") + value.prefix(value.count - digits.count)
        return SetupLocalization.format(remaining ? "%@ left" : "%@ used", bundle: bundle, prefix + amount)
    }
}

/// Reset copy shared by the quota cards and their regression tests.
nonisolated enum NotchUsageResetText {
    static func validDate(_ reset: Date?) -> Date? {
        // Keep timestamps within the supported four-digit calendar range.
        guard let reset, (0...253_402_300_799).contains(reset.timeIntervalSince1970) else { return nil }
        return reset
    }

    static func timestamp(_ reset: Date, bundle: Bundle = .main) -> String {
        reset.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().timeZone(.specificName(.short))
            .locale(SetupLocalization.locale(bundle: bundle)))
    }

    static func label(_ reset: Date?, now: Date, bundle: Bundle = .main) -> String {
        guard let reset = validDate(reset) else { return SetupLocalization.text("Reset time unavailable", bundle: bundle) }
        guard reset > now else { return SetupLocalization.text("Reset passed · refresh needed", bundle: bundle) }
        let seconds = reset.timeIntervalSince(now)
        if seconds < 60 { return SetupLocalization.text("Resets in <1m", bundle: bundle) }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return SetupLocalization.format("Resets in %lldm", bundle: bundle, Int64(minutes)) }
        let hours = minutes / 60
        if hours < 48 {
            let remainder = minutes % 60
            return remainder == 0 ? SetupLocalization.format("Resets in %lldh", bundle: bundle, Int64(hours))
                : SetupLocalization.format("Resets in %lldh %lldm", bundle: bundle, Int64(hours), Int64(remainder))
        }
        let days = hours / 24
        let remainder = hours % 24
        return remainder == 0 ? SetupLocalization.format("Resets in %lldd", bundle: bundle, Int64(days))
            : SetupLocalization.format("Resets in %lldd %lldh", bundle: bundle, Int64(days), Int64(remainder))
    }
}

nonisolated struct NotchUsageReading: Codable, Sendable {
    let windows: [NotchUsageWindow]
    let fetchedAt: Date
    // Model names/details and session metadata stay memory-only.
    var runtimeDetails: [String] = []
    var resetCreditsSummary: NotchUsageResetCredits? = nil
    private enum CodingKeys: String, CodingKey { case windows, fetchedAt }
    func isStale(at date: Date, for window: NotchUsageWindow? = nil) -> Bool {
        date.timeIntervalSince(fetchedAt) > 300 || window?.hasReset(at: date) == true
    }

    var quotaResetDates: [Date] {
        Set(windows.compactMap(\.reportedReset).filter { $0 > fetchedAt }).sorted()
    }
}

nonisolated struct NotchUsageResetCredits: Equatable, Sendable {
    let available: Int
    let nextExpiration: Date?

    nonisolated struct Observation: Equatable, Sendable {
        let credits: NotchUsageResetCredits
        let date: Date
    }

    static func current(detail: Observation?, summary: Observation?, now: Date) -> Self? {
        // Prefer details on a tie, since they may include expiration dates.
        let latest = if let detail, let summary {
            detail.date >= summary.date ? detail : summary
        } else {
            detail ?? summary
        }
        guard let latest, (0...300).contains(now.timeIntervalSince(latest.date)),
              latest.credits.nextExpiration.map({ $0 > now }) ?? true else { return nil }
        return latest.credits
    }

    /// CodeNotch's Codex detail reads the account's reset-credit response.
    /// A missing or unrecognized payload is distinct from a reported zero.
    static func codex(from data: Data, now: Date = .now) -> Self? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return codex(object, now: now)
    }

    static func codexUsageSummary(from data: Data, now: Date = .now) -> Self? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let summary = object["rate_limit_reset_credits"] as? [String: Any] else { return nil }
        return codex(summary, now: now)
    }

    static func claudeUsageSummary(from data: Data, now: Date = .now) -> Self? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let summary = root["cedar_ember"] as? [String: Any],
              let eligible = boolean(summary["eligible"]),
              let grants = summary["grants"] as? [Any] else { return nil }
        if !eligible {
            return summary["ineligible_reason"] as? String == "surface" ? nil : .init(available: 0, nextExpiration: nil)
        }

        var validGrant = false
        var seen = Set<String>()
        var count = 0
        var nextExpiration: Date?
        for grant in grants.compactMap({ $0 as? [String: Any] }) {
            guard let id = grant["id"] as? String, !id.isEmpty,
                  let number = grant["resets_left"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let available = Int(exactly: number.doubleValue),
                  let starts = NotchUsageParser.date(grant["starts_at"]),
                  let ends = NotchUsageParser.date(grant["ends_at"]), starts < ends,
                  let paused = boolean(grant["paused"]) else { continue }
            validGrant = true
            guard seen.insert(id).inserted, available > 0, !paused, starts <= now, ends > now else { continue }
            let (total, overflow) = count.addingReportingOverflow(available)
            guard !overflow else { return nil }
            count = total
            nextExpiration = min(nextExpiration ?? ends, ends)
        }
        guard grants.isEmpty || validGrant else { return nil }
        return .init(available: count, nextExpiration: nextExpiration)
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func codex(_ object: [String: Any], now: Date) -> Self? {
        let rawCredits = object["credits"] as? [[String: Any]]
        let active = (rawCredits ?? []).filter { credit in
            guard credit["status"] as? String == "available" else { return false }
            return NotchUsageParser.date(credit["expires_at"]).map { $0 > now } ?? true
        }
        let reportedCount = (object["available_count"] as? NSNumber).flatMap { number -> Int? in
            guard CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let count = Int(exactly: number.doubleValue), count >= 0 else { return nil }
            return count
        }
        guard let count = reportedCount ?? rawCredits.map({ _ in active.count }) else { return nil }
        return Self(available: count, nextExpiration: count > 0
            ? active.compactMap { NotchUsageParser.date($0["expires_at"]) }.min() : nil)
    }
}

nonisolated enum NotchUsageFailure: Error {
    case signIn, keychainAccess, unavailable, expired, scanLimit
    case rateLimited(TimeInterval), guidance(String)
}

/// Never substitutes zero for missing fields or a changed provider response.
nonisolated enum NotchUsageParser {
    static func parse(_ data: Data, provider: NotchUsageProvider, now: Date = .now) throws -> [NotchUsageWindow] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw NotchUsageFailure.unavailable }
        var windows: [NotchUsageWindow] = []
        func add(_ id: String, _ title: String, percent: Any?, reset: Date?,
                 duration: TimeInterval? = nil, group: String? = nil) {
            guard let number = percent as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, (0...100_000).contains(number.doubleValue) else { return }
            guard !windows.contains(where: { $0.id == id }) else { return }
            windows.append(NotchUsageWindow(id: id, title: title, usedPercent: number.doubleValue,
                                           resetsAt: reset, group: group, duration: duration))
        }
        if let spec = provider.spec {
            let found = try parseCustom(root, spec: spec)
            return found
        }
        switch provider {
        case .codex:
            func resetDate(_ window: [String: Any]) -> Date? {
                date(window["reset_at"]) ?? number(window["reset_after_seconds"]).flatMap {
                    $0 > 0 ? NotchUsageResetText.validDate(now.addingTimeInterval($0)) : nil
                }
            }
            func addWindows(_ value: Any?, prefix: String = "", group: String? = nil) {
                guard let limits = value as? [String: Any] else { return }
                for (id, fallback) in [("primary_window", "Session"), ("secondary_window", "Weekly")] {
                    guard let window = limits[id] as? [String: Any] else { continue }
                    let duration = number(window["limit_window_seconds"]).flatMap { (1...31_622_400).contains($0) ? $0 : nil }
                    let title = [group, duration.map { codexTitle($0) } ?? fallback].compactMap { $0 }.joined(separator: " · ")
                    add(prefix + id, title, percent: window["used_percent"],
                        reset: resetDate(window), duration: duration, group: group)
                }
            }
            addWindows(root["rate_limit"])
            for extra in root["additional_rate_limits"] as? [[String: Any]] ?? [] {
                func cleaned(_ key: String) -> String? {
                    let text = (extra[key] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    return text.isEmpty ? nil : text
                }
                let name = cleaned("limit_name")
                let feature = cleaned("metered_feature")
                let identifier = (feature ?? name)?.lowercased()
                if name?.localizedCaseInsensitiveContains("spark") == true || identifier == "codex_bengalfox" {
                    addWindows(extra["rate_limit"], prefix: "spark_", group: "Spark")
                } else if let identifier, let label = name ?? feature {
                    let title = String(label.replacingOccurrences(of: "_", with: " ").prefix(64))
                    addWindows(extra["rate_limit"], prefix: "extra:\(identifier):", group: title)
                }
            }
            addWindows(root["code_review_rate_limit"], prefix: "review_", group: "Code review")
            if let spend = value(at: "spend_control.individual_limit", in: root) as? [String: Any],
               let usedPercent = number(spend["used_percent"]) {
                add("workspace_credits", "Workspace credits", percent: usedPercent, reset: resetDate(spend), group: "Workspace")
            }
        case .claude:
            let named: [(id: String, kind: String, title: String, model: String?, duration: TimeInterval)] = [
                ("five_hour", "session", "5 hours", nil, 5 * 3600),
                ("seven_day", "weekly_all", "Weekly", nil, 7 * 86_400),
                ("seven_day_sonnet", "weekly_sonnet", "Sonnet weekly", "Sonnet", 7 * 86_400),
                ("seven_day_opus", "weekly_opus", "Opus · Weekly", "Opus", 7 * 86_400),
            ]
            let limits = (root["limits"] as? [Any] ?? []).prefix(32)
            for limit in limits.compactMap({ $0 as? [String: Any] }) {
                guard let kind = limit["kind"] as? String, !kind.isEmpty, kind.utf8.count <= 64,
                      kind.rangeOfCharacter(from: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-")).inverted) == nil else { continue }
                let scopedModel = value(at: "scope.model", in: limit) as? [String: Any]
                let name = claudeLimitLabel(scopedModel?["display_name"] as? String)
                let reset = date(limit["resets_at"])
                if let spec = named.first(where: { $0.kind == kind }) {
                    let namedWindow = root[spec.id] as? [String: Any]
                    add(spec.id, spec.title, percent: limit["percent"], reset: reset ?? date(namedWindow?["resets_at"]),
                        duration: spec.duration, group: spec.model)
                } else {
                    let weekly = kind.hasPrefix("weekly_")
                    let label = name ?? (weekly ? kind.dropFirst(7) : kind[...]).replacingOccurrences(of: "_", with: " ").capitalized
                    guard !label.isEmpty else { continue }
                    let scopeID = claudeLimitLabel(scopedModel?["id"] as? String) ?? label
                    let title = weekly ? "\(label) · Weekly" : label
                    add("claude:\(kind):\(scopeID)", title, percent: limit["percent"], reset: reset,
                        duration: weekly ? 7 * 86_400 : nil, group: label)
                }
            }
            for spec in named {
                let (id, _, title, model, duration) = spec
                if let window = root[id] as? [String: Any] {
                    add(id, title, percent: window["utilization"], reset: date(window["resets_at"]), duration: duration, group: model)
                }
            }
            let core = ["five_hour": 0, "seven_day": 1]
            windows.sort { (core[$0.id] ?? 2, $0.title, $0.id) < (core[$1.id] ?? 2, $1.title, $1.id) }
        case .cursor:
            let usage = root["individualUsage"] as? [String: Any] ?? [:]
            let plan = usage["plan"] as? [String: Any] ?? [:]
            let reset = date(root["billingCycleEnd"])
            add("auto", "Auto", percent: plan["autoPercentUsed"], reset: reset)
            add("api", "API", percent: plan["apiPercentUsed"], reset: reset)
            if windows.isEmpty, let overall = usage["overall"] as? [String: Any],
               let used = overall["used"] as? Double, let limit = overall["limit"] as? Double, limit > 0 {
                add("included", "Included", percent: used / limit * 100, reset: reset)
            }
        default: throw NotchUsageFailure.unavailable
        }
        guard !windows.isEmpty else { throw NotchUsageFailure.unavailable }
        return windows
    }
    private static func claudeLimitLabel(_ text: String?) -> String? {
        guard let text else { return nil }
        let label = String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(64))
        return label.isEmpty ? nil : label
    }

    /// Upstream `CodexUsage.label(windowSeconds:)`, in HeyMate's short titles.
    static func codexTitle(_ seconds: Double, bundle: Bundle? = nil) -> String {
        let minutes = seconds / 60
        func title(_ format: String, _ value: Int) -> String {
            if let bundle { return SetupLocalization.format(format, bundle: bundle, Int64(value)) }
            return String(format: format, Int64(value))
        }
        if minutes < 60 { return title("%lldm", Int(minutes)) }
        if minutes < 60 * 24 { return title("%lld hours", Int(minutes / 60)) }
        switch Int((minutes / (60 * 24)).rounded()) {
        case 7: return bundle.map { SetupLocalization.text("Weekly", bundle: $0) } ?? "Weekly"
        case 30: return bundle.map { SetupLocalization.text("Monthly", bundle: $0) } ?? "Monthly"
        case let days: return title("%lld days", days)
        }
    }
    static func value(at path: String, in root: Any) -> Any? {
        var current: Any? = root
        for part in path.split(separator: ".").map(String.init) {
            if let object = current as? [String: Any] { current = object[part] }
            else if let list = current as? [Any], let index = Int(part), list.indices.contains(index) { current = list[index] }
            else { return nil }
        }
        return current
    }
    static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.doubleValue }
        if let text = value as? String { return Double(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }
    static func parseCustom(_ root: [String: Any], spec: NotchCustomProviderSpec) throws -> [NotchUsageWindow] {
        var percent = spec.percentPath.isEmpty ? nil : number(value(at: spec.percentPath, in: root))
        if percent == nil, !spec.usedPath.isEmpty, !spec.limitPath.isEmpty,
           let used = number(value(at: spec.usedPath, in: root)),
           let limit = number(value(at: spec.limitPath, in: root)), limit > 0 { percent = used / limit * 100 }
        guard let percent, percent.isFinite, (0...100_000).contains(percent) else { throw NotchUsageFailure.unavailable }
        let reset = spec.resetPath.isEmpty ? nil : date(value(at: spec.resetPath, in: root))
        return [NotchUsageWindow(id: "usage", title: "Usage", usedPercent: percent, resetsAt: reset)]
    }
    static func date(_ value: Any?) -> Date? {
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let epoch = number.doubleValue
            guard epoch > 0 else { return nil }
            return NotchUsageResetText.validDate(Date(timeIntervalSince1970: epoch > 1e11 ? epoch / 1000 : epoch))
        }
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return NotchUsageResetText.validDate(formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text))
    }
}

/// Refuse redirects so a provider session can never follow a redirect to another host.
nonisolated final class NotchUsageRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class NotchUsageStore: ObservableObject {
    static let shared = NotchUsageStore()
    private static let enabledKey = "heymate.notch.usageProviders.v1"
    private static let customKey = "heymate.notch.customUsageProviders.v1"
    @Published private(set) var enabled: Set<NotchUsageProvider> = []
    @Published private(set) var customProviders: [NotchCustomProviderSpec] = []
    /// Native providers first, then the ones the user added.
    var providers: [NotchUsageProvider] {
        CNProviderOrder.arrange(NotchUsageProvider.allCases + customProviders.map { NotchUsageProvider(rawValue: $0.id) }, by: providerOrder, id: \.rawValue)
    }
    var displayedProviders: [NotchUsageProvider] { displayedProviders(at: .now) }
    func displayedProviders(at date: Date) -> [NotchUsageProvider] {
        let configured = providers.filter { enabled.contains($0) }
        guard ringOrder == .remaining else { return configured }
        func currentUsed(_ provider: NotchUsageProvider) -> Double? {
            guard let window = headline(provider), !quotaIsStale(window, for: provider, at: date) else { return nil }
            return window.usedPercent
        }
        return configured.enumerated().sorted {
            let left = currentUsed($0.element)
            let right = currentUsed($1.element)
            // Upstream ProviderOrder tiers: usable, shut with room, spent,
            // then unknown/count-only. Manual order breaks ties.
            @MainActor func tier(_ provider: NotchUsageProvider, _ used: Double?) -> Int {
                if let used, used >= 100 { return 2 }
                if isBlocked(provider, at: date) { return 1 }
                return used == nil ? 3 : 0
            }
            let leftTier = tier($0.element, left), rightTier = tier($1.element, right)
            if leftTier != rightTier { return leftTier < rightTier }
            if let left, let right, left != right { return left < right }
            return $0.offset < $1.offset
        }.map(\.element)
    }
    /// Connected custom sources stay beside existing accounts; adding opt-in
    /// providers must not bury them behind nine disconnected placeholders.
    /// The tool closest to its limit, as one figure for a tab or a rail row.
    var tightestHeadline: String? {
        let tightest = displayedProviders.compactMap { headline($0) }.filter { $0.usedPercent != nil }
            .max { ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) }
        return tightest.map { $0.headline(remaining: showsRemaining) + (showsRemaining ? " left" : "") }
    }
    var overviewProviders: [NotchUsageProvider] { displayedProviders + providers.filter { !enabled.contains($0) } }
    var idleProviders: [NotchUsageProvider] { idleProviders(at: .now) }
    func idleProviders(at date: Date) -> [NotchUsageProvider] {
        showsIdleUsage ? displayedProviders(at: date).filter { !hiddenIdleProviders.contains($0.rawValue) } : []
    }
    @Published private(set) var hiddenIdleProviders: Set<String> = []
    @Published var showsIdleUsage = true { didSet { defaults.set(showsIdleUsage, forKey: "heymate.notch.showsIdleUsage") } }
    @Published var showsRemaining = false { didSet { defaults.set(showsRemaining, forKey: "heymate.notch.showsRemaining") } }
    @Published var showsWeeklyRing = false { didSet { defaults.set(showsWeeklyRing, forKey: "heymate.notch.showsWeeklyRing") } }
    nonisolated static let reduceMotionKey = "heymate.notch.reducesMotion"
    @Published var reducesMotion = false { didSet { defaults.set(reducesMotion, forKey: Self.reduceMotionKey) } }
    @Published var ringOrder: NotchRingOrder = .manual { didSet { defaults.set(ringOrder.rawValue, forKey: "heymate.notch.ringOrder") } }
    @Published private(set) var providerOrder: [String] = []
    @Published private(set) var sessions: [NotchUsageProvider: [CNAgentSession]] = [:]
    private var activityTask: Task<Void, Never>?
    private var activityGeneration = UUID()
    @Published private(set) var readings: [NotchUsageProvider: NotchUsageReading] = [:]
    @Published private(set) var status: [NotchUsageProvider: String] = [:]
    @Published private(set) var refreshing: Set<NotchUsageProvider> = []
    private var tasks: [NotchUsageProvider: Task<Void, Never>] = [:]
    private var generations: [NotchUsageProvider: UUID] = [:]
    private var attemptedQuotaResets: [NotchUsageProvider: Date] = [:]
    private var queuedQuotaResets: [NotchUsageProvider: Set<Date>] = [:]
    private var timer: Timer?
    private let defaults: UserDefaults
    private let client: URLSession
    private let fetchReading: @Sendable (NotchUsageProvider, Bool, URLSession) async throws -> NotchUsageReading
    /// Claude Code's own `/usage`, tried before the rate-limited endpoint.
    private let claudeCLIReading: (@Sendable () async throws -> NotchUsageReading)?
    /// One `claude` subprocess per this interval on timer refreshes.
    static let claudeCLIInterval: TimeInterval = 240

    init(defaults: UserDefaults = .standard, fetchReading: (@Sendable (NotchUsageProvider, Bool, URLSession) async throws -> NotchUsageReading)? = nil,
         claudeCLIReading: (@Sendable () async throws -> NotchUsageReading)? = nil) {
        self.defaults = defaults
        self.fetchReading = fetchReading ?? { provider, interactive, client in try await Self.fetch(provider, interactive: interactive, client: client) }
        // Injected readers and hosted tests never spawn the real CLI.
        self.claudeCLIReading = claudeCLIReading ?? (fetchReading == nil && !HeyMateDataDirectory.isHostingTests ? {
            guard let cli = CNClaudeUsageCLI.locate() else { throw NotchUsageFailure.unavailable }
            return try await cli.reading()
        } : nil)
        showsIdleUsage = defaults.object(forKey: "heymate.notch.showsIdleUsage") as? Bool ?? true
        showsRemaining = defaults.bool(forKey: "heymate.notch.showsRemaining")
        showsWeeklyRing = defaults.bool(forKey: "heymate.notch.showsWeeklyRing")
        reducesMotion = defaults.bool(forKey: Self.reduceMotionKey)
        ringOrder = NotchRingOrder(rawValue: defaults.string(forKey: "heymate.notch.ringOrder") ?? "") ?? .manual
        hiddenIdleProviders = Set(defaults.stringArray(forKey: "heymate.notch.hiddenIdleProviders") ?? [])
        providerOrder = defaults.stringArray(forKey: "heymate.notch.providerOrder") ?? []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        client = URLSession(configuration: configuration, delegate: NotchUsageRedirectGuard(), delegateQueue: nil)
        if let data = defaults.data(forKey: Self.customKey),
           let list = try? JSONDecoder().decode([NotchCustomProviderSpec].self, from: data) {
            customProviders = list.filter(\.isValid)
        }
        NotchCustomProviderRegistry.set(customProviders)
        let known = Set(providers)
        enabled = Set((defaults.stringArray(forKey: Self.enabledKey) ?? []).map(NotchUsageProvider.init(rawValue:)).filter(known.contains))
        for provider in enabled {
            if let data = defaults.data(forKey: "heymate.notch.usage.\(provider.rawValue)"),
               let reading = try? JSONDecoder().decode(NotchUsageReading.self, from: data) { readings[provider] = reading }
        }
    }
    func start() {
        guard timer == nil else { return }
        refresh()
        startActivityMonitoring()
        timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }
    func stop() {
        timer?.invalidate(); timer = nil
        activityTask?.cancel(); activityTask = nil
        activityGeneration = UUID(); sessions.removeAll()
        tasks.values.forEach { $0.cancel() }; tasks.removeAll(); generations.removeAll(); refreshing.removeAll()
        queuedQuotaResets.removeAll()
    }
    func setIdleVisible(_ visible: Bool, provider: NotchUsageProvider) {
        if visible { hiddenIdleProviders.remove(provider.rawValue) } else { hiddenIdleProviders.insert(provider.rawValue) }
        defaults.set(Array(hiddenIdleProviders), forKey: "heymate.notch.hiddenIdleProviders")
    }
    func headline(_ provider: NotchUsageProvider) -> NotchUsageWindow? {
        let windows = readings[provider]?.windows ?? []
        if provider == .claude {
            return windows.first { $0.id == "five_hour" } ?? windows.first { $0.id == "seven_day" }
        }
        let preferred: String?
        switch provider {
        case .codex: preferred = "primary_window"
        case .cursor: preferred = "auto"
        case .kimi, .opencode: preferred = "rolling"
        case .copilot: preferred = "premium_interactions"
        case .glm: preferred = "session"
        case .grok: preferred = "credits"
        default: preferred = nil
        }
        return preferred.flatMap { id in windows.first { $0.id == id } } ?? windows.first
    }
    func weeklyQuota(_ provider: NotchUsageProvider) -> NotchUsageWindow? {
        let head = headline(provider)
        if provider == .claude {
            return head?.id == "five_hour" ? readings[provider]?.windows.first { $0.id == "seven_day" } : nil
        }
        return readings[provider]?.windows.first {
            $0.id != head?.id && $0.group == head?.group
                && ($0.id.lowercased().contains("week") || $0.id == "secondary_window" || $0.id == "seven_day" || ($0.duration ?? 0) >= 6 * 86400)
        }
    }
    func weeklyWindow(_ provider: NotchUsageProvider) -> NotchUsageWindow? {
        showsWeeklyRing ? weeklyQuota(provider) : nil
    }
    func quotaIsStale(_ window: NotchUsageWindow?, for provider: NotchUsageProvider, at date: Date) -> Bool {
        status[provider] != nil || readings[provider]?.isStale(at: date, for: window) == true
    }
    func isBlocked(_ provider: NotchUsageProvider, at date: Date = .now) -> Bool {
        [headline(provider), weeklyQuota(provider)].compactMap { $0 }.contains { window in
            (window.usedPercent ?? 0) >= 100 && !quotaIsStale(window, for: provider, at: date)
        }
    }
    func moveProvider(_ provider: NotchUsageProvider, offset: Int) {
        var order = providers.map(\.rawValue)
        guard let index = order.firstIndex(of: provider.rawValue), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        providerOrder = order
        defaults.set(order, forKey: "heymate.notch.providerOrder")
    }
    private func startActivityMonitoring() {
        activityTask?.cancel()
        let generation = UUID()
        activityGeneration = generation
        activityTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let enabled = self.enabled
                let found = await NotchExternalActivity.scan(enabled: enabled)
                guard !Task.isCancelled, self.activityGeneration == generation else { return }
                self.sessions = found.filter { self.enabled.contains($0.key) }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }
    func setEnabled(_ value: Bool, provider: NotchUsageProvider) {
        guard providers.contains(provider) else { return }
        if value {
            enabled.insert(provider)
            refresh(provider, interactive: true)
        } else {
            enabled.remove(provider)
            generations[provider] = UUID()
            tasks.removeValue(forKey: provider)?.cancel()
            refreshing.remove(provider)
            readings.removeValue(forKey: provider)
            attemptedQuotaResets.removeValue(forKey: provider)
            queuedQuotaResets.removeValue(forKey: provider)
            status.removeValue(forKey: provider)
            sessions.removeValue(forKey: provider)
            defaults.removeObject(forKey: "heymate.notch.usage.\(provider.rawValue)")
        }
        defaults.set(enabled.map(\.rawValue), forKey: Self.enabledKey)
        if timer != nil { startActivityMonitoring() }
    }
    func addCustom(_ spec: NotchCustomProviderSpec, token: String) {
        guard spec.isValid else { return }
        if let index = customProviders.firstIndex(where: { $0.id == spec.id }) { customProviders[index] = spec }
        else { customProviders.append(spec) }
        NotchCustomProviderRegistry.set(customProviders)
        NotchCustomToken.save(token, id: spec.id)
        persistCustom()
        let provider = NotchUsageProvider(rawValue: spec.id)
        defaults.removeObject(forKey: "heymate.notch.usageRetry.\(spec.id)")
        if enabled.contains(provider) { tasks.removeValue(forKey: provider)?.cancel(); refresh(provider) }
        else { setEnabled(true, provider: provider) }
    }
    func removeCustom(id: String) {
        let provider = NotchUsageProvider(rawValue: id)
        setEnabled(false, provider: provider)
        customProviders.removeAll { $0.id == id }
        NotchCustomProviderRegistry.set(customProviders)
        NotchCustomToken.delete(id: id)
        persistCustom()
    }
    private func persistCustom() {
        if let data = try? JSONEncoder().encode(customProviders) { defaults.set(data, forKey: Self.customKey) }
    }
    /// Refresh enabled usage sources. Limit Claude's CLI to once per interval.
    func refresh() {
        for provider in enabled {
            if provider == .claude, claudeCLIReading != nil, status[provider] == nil,
               let fetched = readings[provider]?.fetchedAt, Date().timeIntervalSince(fetched) < Self.claudeCLIInterval { continue }
            refresh(provider)
        }
    }

    /// One automatic attempt for a just-elapsed threshold, even if multiple
    /// quota rows share it or the provider repeats the old timestamp.
    func refreshAfterQuotaReset(_ provider: NotchUsageProvider, now: Date = .now) {
        guard enabled.contains(provider),
              let reset = readings[provider]?.quotaResetDates.last(where: { $0 <= now }),
              now.timeIntervalSince(reset) <= 30,
              reset > (attemptedQuotaResets[provider] ?? .distantPast) else { return }
        attemptedQuotaResets[provider] = reset
        if tasks[provider] != nil {
            queuedQuotaResets[provider, default: []].insert(reset)
            return
        }
        refresh(provider)
    }

    func refresh(_ provider: NotchUsageProvider, interactive: Bool = false) {
        guard enabled.contains(provider), tasks[provider] == nil else { return }
        let retryKey = "heymate.notch.usageRetry.\(provider.rawValue)"
        let retryAt = defaults.double(forKey: retryKey)
        let endpointHeld = retryAt > Date().timeIntervalSince1970
        // The CLI does not share the endpoint's backoff, so Claude still reads.
        let claudeCLI = provider == .claude ? claudeCLIReading : nil
        if endpointHeld && claudeCLI == nil {
            status[provider] = SetupLocalization.text("Rate limited — waiting to retry")
            return
        }
        let generation = UUID()
        generations[provider] = generation
        refreshing.insert(provider)
        tasks[provider] = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generations[provider] == generation {
                    self.tasks[provider] = nil
                    self.refreshing.remove(provider)
                    // A read started before the reset may still return the old window.
                    if let queued = self.queuedQuotaResets.removeValue(forKey: provider),
                       self.readings[provider]?.windows.contains(where: { window in
                           window.reportedReset.map(queued.contains) == true
                       }) == true {
                        self.refresh(provider)
                    }
                }
            }
            do {
                let client = self.client
                let fetchReading = self.fetchReading
                let worker = Task.detached(priority: .utility) {
                    if let claudeCLI {
                        do { return try await claudeCLI() } catch is CancellationError { throw CancellationError() } catch {}
                        if endpointHeld { throw NotchUsageFailure.rateLimited(retryAt - Date().timeIntervalSince1970) }
                    }
                    return try await fetchReading(provider, interactive, client)
                }
                let reading = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard self.enabled.contains(provider), self.generations[provider] == generation else { return }
                self.readings[provider] = reading
                self.status[provider] = nil
                self.defaults.removeObject(forKey: retryKey)
                self.defaults.set(try JSONEncoder().encode(reading), forKey: "heymate.notch.usage.\(provider.rawValue)")
            } catch is CancellationError { return }
            catch {
                guard self.enabled.contains(provider), self.generations[provider] == generation else { return }
                switch error {
                case NotchUsageFailure.signIn, CNUsageProviderError.needsAuth:
                    self.readings[provider] = nil
                    self.defaults.removeObject(forKey: "heymate.notch.usage.\(provider.rawValue)")
                    self.status[provider] = SetupLocalization.format("Sign in to %@", bundle: .main, provider.name)
                case NotchUsageFailure.keychainAccess: self.status[provider] = SetupLocalization.text("Allow Keychain access to read usage")
                case NotchUsageFailure.expired, CNUsageProviderError.credentialExpired:
                    self.status[provider] = SetupLocalization.format("Session expired — open %@ to renew", bundle: .main, provider.name)
                case NotchUsageFailure.scanLimit:
                    self.status[provider] = SetupLocalization.text("Local history exceeds scan limits — reading unavailable")
                case NotchUsageFailure.guidance(let message), CNUsageProviderError.nothingMetered(let message):
                    self.status[provider] = message
                case NotchUsageFailure.rateLimited(let delay), CNUsageProviderError.rateLimited(let delay):
                    self.defaults.set(Date().addingTimeInterval(max(120, delay)).timeIntervalSince1970, forKey: retryKey)
                    self.status[provider] = SetupLocalization.text("Rate limited — waiting to retry")
                default: self.status[provider] = SetupLocalization.text("Usage unavailable")
                }
            }
        }
    }

    nonisolated private static func fetch(_ provider: NotchUsageProvider, interactive: Bool, client: URLSession) async throws -> NotchUsageReading {
        if provider.capability != nil { return try await NotchCodenotchReader.fetch(provider, client: client) }
        let request = try CNReadBudget.scan { try Self.request(provider, interactive: interactive) }
        let data = try await NotchCodenotchReader.response(request, client: client)
        let now = Date()
        let credits: NotchUsageResetCredits? = switch provider {
        case .codex: NotchUsageResetCredits.codexUsageSummary(from: data, now: now)
        case .claude: NotchUsageResetCredits.claudeUsageSummary(from: data, now: now)
        default: nil
        }
        return NotchUsageReading(windows: try NotchUsageParser.parse(data, provider: provider, now: now), fetchedAt: now,
                                 resetCreditsSummary: credits)
    }

    func codexResetCredits() async -> NotchUsageResetCredits? {
        guard enabled.contains(.codex), !HeyMateDataDirectory.isHostingTests else { return nil }
        let client = client
        let worker = Task.detached(priority: .utility) {
            guard var request = try? CNReadBudget.scan({ try Self.request(.codex, interactive: false) }) else {
                return nil as NotchUsageResetCredits?
            }
            request.url = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")
            request.setValue("codex-1", forHTTPHeaderField: "OpenAI-Beta")
            guard let data = try? await NotchCodenotchReader.response(request, client: client) else { return nil }
            return NotchUsageResetCredits.codex(from: data)
        }
        let credits = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        return !Task.isCancelled && enabled.contains(.codex) ? credits : nil
    }

    nonisolated private static func request(_ provider: NotchUsageProvider, interactive: Bool) throws -> URLRequest {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var request: URLRequest
        if let spec = provider.spec {
            guard let url = spec.endpoint else { throw NotchUsageFailure.unavailable }
            request = URLRequest(url: url)
            if let token = NotchCustomToken.load(id: spec.id, interactive: interactive), !token.isEmpty {
                let header = spec.headerName.trimmingCharacters(in: .whitespaces)
                let name = header.isEmpty ? "Authorization" : header
                let bearer = name.lowercased() == "authorization" && !token.lowercased().hasPrefix("bearer ")
                request.setValue(bearer ? "Bearer \(token)" : token, forHTTPHeaderField: name)
            }
            request.timeoutInterval = 15
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request
        }
        switch provider {
        case .codex:
            let root = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
                ?? home.appendingPathComponent(".codex")
            guard let data = try? CNReadBudget.data(root.appendingPathComponent("auth.json")),
                  let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tokens = auth["tokens"] as? [String: Any],
                  let token = tokens["access_token"] as? String, !token.isEmpty else { throw NotchUsageFailure.signIn }
            request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let id = tokens["account_id"] as? String { request.setValue(id, forHTTPHeaderField: "ChatGPT-Account-Id") }
        case .claude:
            var result: CFTypeRef?
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "Claude Code-credentials", kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
                kSecUseAuthenticationUI as String: interactive ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail]
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess, let data = result as? Data else {
                throw status == errSecInteractionNotAllowed || status == errSecAuthFailed || status == errSecUserCanceled
                    ? NotchUsageFailure.keychainAccess : NotchUsageFailure.signIn
            }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let oauth = root["claudeAiOauth"] as? [String: Any],
                  let token = oauth["accessToken"] as? String, !token.isEmpty else { throw NotchUsageFailure.signIn }
            request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        case .cursor:
            let path = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb").path
            var database: OpaquePointer?
            guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                if let database { sqlite3_close(database) }
                throw NotchUsageFailure.signIn
            }
            defer { sqlite3_close(database) }
            sqlite3_busy_timeout(database, 100)
            func value(_ key: String) -> String? {
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(database, "SELECT value FROM ItemTable WHERE key = ?", -1, &statement, nil) == SQLITE_OK else { return nil }
                defer { sqlite3_finalize(statement) }
                return key.withCString { pointer in
                    sqlite3_bind_text(statement, 1, pointer, -1, nil)
                    guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
                    return String(cString: text)
                }
            }
            guard let stored = value("cursorAuth/accessToken"), !stored.isEmpty else { throw NotchUsageFailure.signIn }
            // Newer Grok Build versions encrypt the token at rest.
            let token = try CursorSafeStorage.decrypt(stored, interactive: interactive)
            var account = value("cursorAuth/stripeMembershipAuthId")
            if account?.isEmpty != false {
                let parts = token.split(separator: ".")
                if parts.count == 3 {
                    var body = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                    body += String(repeating: "=", count: (4 - body.count % 4) % 4)
                    if let data = Data(base64Encoded: body), let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        account = claims["sub"] as? String
                    }
                }
            }
            guard let account, !account.isEmpty else { throw NotchUsageFailure.signIn }
            request = URLRequest(url: URL(string: "https://cursor.com/api/usage-summary")!)
            request.setValue("WorkosCursorSessionToken=\(account)::\(token)", forHTTPHeaderField: "Cookie")
        default: throw NotchUsageFailure.unavailable
        }
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
}

/// Tokens for custom usage sources. Keychain only; never preferences, logs or analytics.
nonisolated enum NotchCustomToken {
    private static let service = "HeyMate Notch Usage"
    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
    }
    static func save(_ token: String, id: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, load(id: id) != nil { return }   // keep the saved token when the field is left blank
        delete(id: id)
        guard !trimmed.isEmpty else { return }
        var item = query(id)
        item[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
    static func load(id: String, interactive: Bool = false) -> String? {
        var item = query(id)
        item[kSecUseAuthenticationUI as String] = interactive ? kSecUseAuthenticationUIAllow : kSecUseAuthenticationUIFail
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func delete(id: String) { SecItemDelete(query(id) as CFDictionary) }
}

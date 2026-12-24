//
//  HeyMateAnalytics.swift
//  HeyMate
//
//  Product analytics. A new install starts with it on, after the welcome
//  tour's first screen has said so and offered the switch; in the EU, the UK
//  and their neighbours that screen asks instead, and no answer means off.
//  Installs that finished the tour before this rule stay as they were.
//
//  Every event HeyMate can send is a case of `HeyMateAnalytics.Event`, so
//  the full list of names and properties is readable in one place and
//  checked by the privacy tests. Nothing here ever carries user text:
//  transcripts, replies and screen labels are reduced to counts before they
//  reach an event.
//

import Foundation
import Combine

/// Numeric-only projection of model-derived screen text. The original label and
/// commentary are deliberately discarded during initialization so neither can
/// be passed to PostHog or unified logging by accident.
struct ScreenPointingTelemetrySummary {
    let x: Int
    let y: Int
    let labelCharacterCount: Int
    let commentaryCharacterCount: Int

    init(
        coordinate: CGPoint?,
        elementLabel: String?,
        commentary: String? = nil
    ) {
        x = coordinate.map { Int($0.x) } ?? -1
        y = coordinate.map { Int($0.y) } ?? -1
        labelCharacterCount = elementLabel?.count ?? 0
        commentaryCharacterCount = commentary?.count ?? 0
    }

    var analyticsProperties: [String: Any] {
        [
            "x": x,
            "y": y,
            "label_character_count": labelCharacterCount
        ]
    }
}

enum AnalyticsErrorCategory: String {
    case responsePipeline = "response_pipeline"
    case textToSpeech = "text_to_speech"

    var eventName: String {
        switch self {
        case .responsePipeline: return "response_error"
        case .textToSpeech: return "tts_error"
        }
    }
}

/// Bounded error metadata for analytics and logs. `localizedDescription` and
/// NSError userInfo are intentionally never retained.
struct AnalyticsErrorSummary {
    private static let maximumDomainLength = 80
    private static let allowedDomainCharacters = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "._-"))

    let category: AnalyticsErrorCategory
    let domain: String
    let code: Int

    init(category: AnalyticsErrorCategory, error: Error) {
        let nsError = error as NSError
        self.category = category
        domain = Self.boundedDomain(nsError.domain)
        code = nsError.code
    }

    var analyticsProperties: [String: Any] {
        [
            "category": category.rawValue,
            "error_domain": domain,
            "error_code": code
        ]
    }

    private static func boundedDomain(_ rawDomain: String) -> String {
        let domain = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !domain.isEmpty,
              domain.unicodeScalars.allSatisfy(allowedDomainCharacters.contains) else {
            return "other"
        }
        return String(domain.prefix(maximumDomainLength))
    }
}

/// Only bounded, app-owned classifications. Never infer an input mode from
/// reply playback, the current screen, message text, or a model's claims.
nonisolated struct AnalyticsInteractionContext: Equatable, Sendable {
    enum Origin: String, CaseIterable, Sendable {
        case user, onboarding, routine, handoff, automatic, unknown
        case localControl = "local_control"
    }

    enum InputMode: String, CaseIterable, Sendable {
        case voice, typed, none, unknown
    }

    let origin: Origin
    let inputMode: InputMode

    static let unknown = Self(origin: .unknown, inputMode: .unknown)
    static let userVoice = Self(origin: .user, inputMode: .voice)
    static let userTyped = Self(origin: .user, inputMode: .typed)
    static let onboarding = Self(origin: .onboarding, inputMode: .unknown)
    static let automatic = Self(origin: .automatic, inputMode: .none)
    static let localControl = Self(origin: .localControl, inputMode: .none)
}

/// A response keeps its initiating context across awaits and child tasks.
/// Overlapping chats cannot overwrite each other's analytics classifications.
nonisolated enum AnalyticsInteractionScope {
    @TaskLocal static var current: AnalyticsInteractionContext?

    @MainActor
    static func task(
        context: AnalyticsInteractionContext,
        operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        Task {
            await $current.withValue(context) { await operation() }
        }
    }
}

enum HeyMateAnalytics {

    /// Something the person used, named only from this list. Never a
    /// connector's name, an idea's text or a file's name.
    enum Feature: String, CaseIterable {
        case dictation
        case visualAnswer = "visual_answer"
        case handsFree = "hands_free"
        case ideaApproved = "idea_approved"
        case ideaAdjusted = "idea_adjusted"
        case ideaSkipped = "idea_skipped"
        case ideaScheduled = "idea_scheduled"
        case routineCreated = "routine_created"
        case mateCreated = "mate_created"
        case connectorConnected = "connector_connected"
        case fileShelved = "file_shelved"

        var defaultContext: AnalyticsInteractionContext {
            switch self {
            case .dictation, .handsFree: return .userVoice
            case .visualAnswer: return .unknown
            default: return .init(origin: .user, inputMode: .none)
            }
        }
    }

    enum Event {
        case appOpened(version: String)
        case notchOpened
        case onboardingStarted
        case onboardingReplayed
        case onboardingDemoTriggered
        case onboardingStepViewed(step: String, isReplay: Bool)
        case onboardingSkipped(step: String, isReplay: Bool)
        case onboardingCompleted(isReplay: Bool)
        case permissionGranted(String)
        case allPermissionsGranted
        case pushToTalkStarted
        case pushToTalkReleased
        case userMessageSent(characterCount: Int)
        case aiResponseReceived(characterCount: Int)
        case elementPointed(ScreenPointingTelemetrySummary)
        case featureUsed(Feature)
        case error(AnalyticsErrorSummary)

        var name: String {
            switch self {
            case .appOpened: return "app_opened"
            case .notchOpened: return "notch_opened"
            case .onboardingStarted: return "onboarding_started"
            case .onboardingReplayed: return "onboarding_replayed"
            case .onboardingDemoTriggered: return "onboarding_demo_triggered"
            case .onboardingSkipped: return "onboarding_skipped"
            case .onboardingCompleted: return "onboarding_completed"
            case .onboardingStepViewed: return "onboarding_step_viewed"
            case .permissionGranted: return "permission_granted"
            case .allPermissionsGranted: return "all_permissions_granted"
            case .pushToTalkStarted: return "push_to_talk_started"
            case .pushToTalkReleased: return "push_to_talk_released"
            case .userMessageSent: return "user_message_sent"
            case .aiResponseReceived: return "ai_response_received"
            case .elementPointed: return "element_pointed"
            case .featureUsed: return "feature_used"
            case .error(let summary): return summary.category.eventName
            }
        }

        var properties: [String: Any]? {
            switch self {
            case .appOpened(let version): return ["app_version": version]
            case .notchOpened: return nil
            case .onboardingStepViewed(let step, let isReplay), .onboardingSkipped(let step, let isReplay):
                return ["step": step, "is_replay": isReplay]
            case .onboardingCompleted(let isReplay): return ["is_replay": isReplay]
            case .permissionGranted(let permission): return ["permission": permission]
            case .userMessageSent(let count), .aiResponseReceived(let count):
                return ["character_count": count]
            case .elementPointed(let summary): return summary.analyticsProperties
            case .featureUsed(let feature): return ["feature": feature.rawValue]
            case .error(let summary): return summary.analyticsProperties
            case .onboardingStarted, .onboardingReplayed, .onboardingDemoTriggered,
                 .allPermissionsGranted, .pushToTalkStarted, .pushToTalkReleased:
                return nil
            }
        }

        var defaultContext: AnalyticsInteractionContext {
            switch self {
            case .appOpened, .permissionGranted, .allPermissionsGranted:
                return .automatic
            case .notchOpened:
                return .init(origin: .user, inputMode: .none)
            case .onboardingStarted, .onboardingReplayed, .onboardingDemoTriggered,
                 .onboardingSkipped, .onboardingStepViewed, .onboardingCompleted:
                return .init(origin: .onboarding, inputMode: .none)
            case .pushToTalkStarted, .pushToTalkReleased:
                return .userVoice
            case .featureUsed(let feature):
                return feature.defaultContext
            case .userMessageSent, .aiResponseReceived, .elementPointed, .error:
                return .unknown
            }
        }

        var inheritsInteractionContext: Bool {
            switch self {
            case .userMessageSent, .aiResponseReceived, .elementPointed, .featureUsed, .error:
                return true
            default:
                return false
            }
        }
    }

    static let shared = UsageAnalytics()
    static func configure() { shared.configure() }
    static func track(_ event: Event, context: AnalyticsInteractionContext? = nil) {
        shared.track(event, context: context)
    }
    static func trackOnce(_ event: Event) { shared.trackOnce(event) }
    static func trackAppOpened() {
        track(.appOpened(version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"))
    }
}

/// Who has to be asked before anything is sent, rather than told and offered
/// a switch: the EU and EEA, the UK, Switzerland and the territories that
/// share their rules. When the Mac doesn't say where it is, ask.
nonisolated enum AnalyticsConsentRegion {
    private static let askingRegions: Set<String> = [
        "AT", "BE", "BG", "HR", "CY", "CZ", "DK", "EE", "FI", "FR", "DE", "GR", "HU", "IE",
        "IT", "LV", "LT", "LU", "MT", "NL", "PL", "PT", "RO", "SK", "SI", "ES", "SE",
        "IS", "LI", "NO", "GB", "CH",
        "AX", "GF", "GP", "MQ", "YT", "RE", "MF", "GI", "GG", "JE", "IM",
    ]
    private static let askingTimeZonePrefixes = [
        "Europe/", "Atlantic/Azores", "Atlantic/Madeira", "Atlantic/Canary",
        "Atlantic/Reykjavik", "Atlantic/Faroe", "Asia/Nicosia", "Asia/Famagusta", "Arctic/Longyearbyen",
    ]

    /// Region and time zone are read on the Mac and never sent. Either one
    /// pointing to Europe is enough, so a US-format Mac in Berlin is asked.
    static func requiresExplicitConsent(regionCode: String?, timeZoneIdentifier: String) -> Bool {
        guard let region = regionCode?.uppercased(), !region.isEmpty else { return true }
        return askingRegions.contains(region)
            || askingTimeZonePrefixes.contains { timeZoneIdentifier.hasPrefix($0) }
    }
}

/// Consent is checked before creating an identity, queue, or network session.
/// Send only our explicit event schema, without SDK autocapture or device enrichment.
@MainActor
final class UsageAnalytics: ObservableObject {
    static let consentKey = "heymate.analytics.optIn.v1"
    static let identityKey = "heymate.analytics.installID.v1"
    /// What has already been reported for this install ID and only counts once.
    static let reportedOnceKey = "heymate.analytics.reportedOnce.v1"
    /// Same key as `CompanionManager.hasCompletedOnboarding`. This file stays
    /// free of app types so its tests can run on their own.
    static let onboardingCompletedKey = "hasCompletedOnboarding"
    static let disclosure = "Tells HeyMate which features you use, how often, and whether you come back. It goes through PostHog, linked by a random install ID. Never messages, screenshots, files, or account details."

    /// Lets other components mirror consent (the MCP script re-reads a file
    /// derived from it). Called after configure() and every consent change.
    static var onConsentChange: ((UserDefaults) -> Void)?

    @Published private(set) var isOptedIn: Bool
    var isAvailable: Bool { apiKey != nil && endpoint != nil }
    /// The person (or the notice they were shown) has settled this already.
    var hasMadeChoice: Bool { defaults.object(forKey: Self.consentKey) != nil }
    /// Ask with two equal answers instead of showing a switch that is on.
    let requiresExplicitConsent: Bool
    /// A new install whose first screen shows the switch on, and which starts
    /// sharing once the person moves past that screen without touching it.
    var isFirstRunDefaultPending: Bool {
        isAvailable && !hasMadeChoice && !requiresExplicitConsent
            && !defaults.bool(forKey: Self.onboardingCompletedKey)
    }
    private let defaults: UserDefaults
    private let apiKey: String?
    private let endpoint: URL?
    private let version: String
    private let now: () -> Date
    private let sendOverride: ((URLRequest) async throws -> Int)?
    private var session: URLSession?
    private var worker: Task<Void, Never>?
    private(set) var pendingEvents: [[String: Any]] = []
    private var generation = UUID()
    /// In-memory copy, because permissions are re-read every 1.5 seconds.
    private var reportedOnce: Set<String>?

    init(defaults: UserDefaults = .standard,
         apiKey: String? = AppBundleConfiguration.stringValue(forKey: "POSTHOG_API_KEY"),
         host: String? = AppBundleConfiguration.stringValue(forKey: "POSTHOG_HOST"),
         version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
         requiresExplicitConsent: Bool = AnalyticsConsentRegion.requiresExplicitConsent(
            regionCode: Locale.current.region?.identifier,
            timeZoneIdentifier: TimeZone.current.identifier),
         now: @escaping () -> Date = Date.init,
         send: ((URLRequest) async throws -> Int)? = nil) {
        self.defaults = defaults
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.apiKey = key.hasPrefix("phc_") || key.hasPrefix("ph_project_") ? key : nil
        // Only the two documented ingestion hosts. Never send to an arbitrary build URL.
        let host = host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = host.isEmpty ? "https://us.i.posthog.com" : host
        self.endpoint = ["https://us.i.posthog.com", "https://eu.i.posthog.com"].contains(base)
            ? URL(string: base + "/batch/") : nil
        self.version = version
        self.requiresExplicitConsent = requiresExplicitConsent
        self.now = now
        self.sendOverride = send
        self.isOptedIn = defaults.bool(forKey: Self.consentKey)
    }

    func configure() {
        // No initialization, identifier creation, or network traffic until an event
        // follows consent. Also forget any identity left by a previous opt-out.
        if !isOptedIn { forgetIdentity() }
        Self.onConsentChange?(defaults)
    }

    func setOptedIn(_ enabled: Bool) {
        guard !enabled || !isOptedIn else { return }
        isOptedIn = enabled
        defaults.set(enabled, forKey: Self.consentKey)
        Self.onConsentChange?(defaults)
        if !enabled {
            generation = UUID()
            worker?.cancel()
            worker = nil
            session?.invalidateAndCancel()
            session = nil
            pendingEvents.removeAll()
            forgetIdentity()
        }
    }

    /// Called when the person leaves the screen that carries the notice.
    /// Does nothing where HeyMate has to ask, after any answer, or on an
    /// install that finished the tour before analytics was on by default.
    func applyFirstRunDefault() {
        guard isFirstRunDefaultPending else { return }
        setOptedIn(true)
    }

    private func forgetIdentity() {
        defaults.removeObject(forKey: Self.identityKey)
        defaults.removeObject(forKey: Self.reportedOnceKey)
        reportedOnce = nil
    }

    /// Reports `event` the first time only for this install ID, so something
    /// re-read at every launch, such as a permission, isn't counted again.
    func trackOnce(_ event: HeyMateAnalytics.Event) {
        guard isOptedIn, isAvailable else { return }
        var reported = reportedOnce ?? Set(defaults.stringArray(forKey: Self.reportedOnceKey) ?? [])
        var name = event.name
        if case .permissionGranted(let permission) = event { name += ":" + permission }
        let isNew = reported.insert(name).inserted
        reportedOnce = reported
        guard isNew else { return }
        defaults.set(reported.sorted(), forKey: Self.reportedOnceKey)
        track(event)
    }

    func track(_ event: HeyMateAnalytics.Event, context: AnalyticsInteractionContext? = nil) {
        guard isOptedIn, isAvailable else { return }
        let id = defaults.string(forKey: Self.identityKey) ?? UUID().uuidString
        defaults.set(id, forKey: Self.identityKey)
        var properties = event.properties ?? [:]
        let context = context
            ?? (event.inheritsInteractionContext ? AnalyticsInteractionScope.current : nil)
            ?? event.defaultContext
        properties["interaction_origin"] = context.origin.rawValue
        properties["input_mode"] = context.inputMode.rawValue
        properties["app_version"] = version
        properties["analytics_schema"] = 1
        properties["$process_person_profile"] = false
        properties["$geoip_disable"] = true
        let timestamp = ISO8601DateFormatter().string(from: now())
        func append(_ name: String, _ properties: [String: Any]) {
            pendingEvents.append(["event": name, "distinct_id": id,
                                  "properties": properties, "timestamp": timestamp,
                                  "uuid": UUID().uuidString])
        }
        append(event.name, properties)
        // Preserve existing derived events and counts. Reports can now exclude
        // unattended/internal messages using interaction_origin = user.
        var activityProperties = properties
        activityProperties["source_event"] = event.name
        switch event {
        case .userMessageSent, .notchOpened:
            append("active_use", activityProperties)
        default: break
        }
        switch event {
        case .aiResponseReceived:
            append("value_received", activityProperties)
        default: break
        }
        // Bounded, memory-only queue. Never replay pre-consent history.
        if pendingEvents.count > 100 { pendingEvents.removeFirst(pendingEvents.count - 100) }
        startWorker()
    }

    private func startWorker() {
        guard worker == nil else { return }
        let token = generation
        worker = Task { [weak self] in
            guard let self else { return }
            var retryDelay: UInt64 = 2
            while !Task.isCancelled, self.isOptedIn, self.generation == token, !self.pendingEvents.isEmpty {
                let batch = Array(self.pendingEvents.prefix(20))
                guard let endpoint = self.endpoint, let apiKey = self.apiKey else { break }
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.timeoutInterval = 15
                request.httpBody = try? JSONSerialization.data(withJSONObject: ["api_key": apiKey, "batch": batch])
                do {
                    let status: Int
                    if let send = self.sendOverride {
                        status = try await send(request)
                    } else {
                        if self.session == nil {
                            let configuration = URLSessionConfiguration.ephemeral
                            configuration.httpCookieStorage = nil
                            configuration.urlCache = nil
                            self.session = URLSession(configuration: configuration)
                        }
                        let (_, response) = try await self.session!.data(for: request)
                        status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    }
                    guard self.generation == token, !Task.isCancelled else { return }
                    if (200..<300).contains(status) || ((400..<500).contains(status) && status != 429) {
                        let sentIDs = Set(batch.compactMap { $0["uuid"] as? String })
                        self.pendingEvents.removeAll { sentIDs.contains($0["uuid"] as? String ?? "") }
                        retryDelay = 2
                        continue
                    }
                } catch { /* Network errors carry no user text into telemetry. */ }
                do { try await Task.sleep(nanoseconds: retryDelay * 1_000_000_000) }
                catch { break }
                retryDelay = min(retryDelay * 2, 60)
            }
            if self.generation == token { self.worker = nil }
        }
    }
}

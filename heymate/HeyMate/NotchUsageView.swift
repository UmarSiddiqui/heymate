import SwiftUI

extension NotchUsageProvider {
    var tint: Color {
        switch self {
        case .codex: return Color(red: 0.57, green: 0.85, blue: 0.72)
        case .claude: return Color(red: 0.89, green: 0.65, blue: 0.49)
        case .cursor: return Color(red: 0.65, green: 0.72, blue: 0.96)
        default:
            // A stable hue per custom source, so two of them never look alike.
            let hue = Double(rawValue.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
            return Color(hue: hue, saturation: 0.38, brightness: 0.95)
        }
    }
}

/// CodeNotch's provider ring, adapted through a narrow HeyMate host boundary.
struct NotchUsageRing: View {
    let provider: NotchUsageProvider
    let window: NotchUsageWindow?
    var stale = false
    var weeklyStale = false
    var size: CGFloat = 28
    var working = false
    var activity: CNActivitySummary? = nil
    var refreshing = false
    var weeklyWindow: NotchUsageWindow? = nil
    var remaining = false
    var reducesMotion = false
    var blocked = false
    var emphasizesBrand = false
    private var summary: CNActivitySummary? {
        activity ?? (working ? CNActivitySummary(sessions: [.init(id: "managed", name: provider.name, detail: "HeyMate", state: .busy, waitingFor: nil, since: .distantPast)]) : nil)
    }
    private var accessibilitySummary: String {
        var parts = [provider.name, window?.detail(remaining: remaining) ?? SetupLocalization.text("Usage unavailable")]
        if stale { parts.append(SetupLocalization.text("Stale reading")) }
        if let weeklyWindow {
            let detail = SetupLocalization.format("%@ · %@", bundle: .main, weeklyWindow.displayTitle(), weeklyWindow.detail(remaining: remaining))
            parts.append(detail)
            if weeklyStale { parts.append(SetupLocalization.text("Stale reading")) }
        }
        if let summary { parts.append(SetupLocalization.text(summary.label.capitalized)) }
        return parts.formatted(.list(type: .and).locale(SetupLocalization.locale()))
    }

    var body: some View {
        CNProviderRing(provider: provider, usedFraction: window?.fraction,
                       weeklyFraction: weeklyWindow?.fraction, showsRemaining: remaining,
                       isStale: stale, isWeeklyStale: weeklyStale, activity: summary, isRefreshing: refreshing,
                       reduceMotion: reducesMotion, isBlocked: blocked, emphasizesBrand: emphasizesBrand)
            .scaleEffect(size / 44).frame(width: size, height: size)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary)
    }
}

@MainActor
struct NotchCompactUsage: View {
    @ObservedObject private var store: NotchUsageStore
    init(store: NotchUsageStore? = nil) { self.store = store ?? .shared }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let providers = store.idleProviders(at: timeline.date)
            HStack(spacing: NotchLayoutMath.compactUsageSpacing) {
                ForEach(providers.prefix(NotchLayoutMath.compactUsageLimit)) { provider in
                    let window = store.headline(provider)
                    let weekly = store.weeklyWindow(provider)
                    NotchUsageRing(provider: provider, window: window,
                                   stale: store.quotaIsStale(window, for: provider, at: timeline.date),
                                   weeklyStale: store.quotaIsStale(weekly, for: provider, at: timeline.date),
                                   size: NotchLayoutMath.compactUsageRingSize,
                                   activity: CNActivitySummary(sessions: store.sessions[provider] ?? []),
                                   refreshing: store.refreshing.contains(provider),
                                   weeklyWindow: weekly, remaining: store.showsRemaining,
                                   reducesMotion: store.reducesMotion, blocked: store.isBlocked(provider, at: timeline.date))
                }
                if providers.count > NotchLayoutMath.compactUsageLimit {
                    Text("+\(providers.count - NotchLayoutMath.compactUsageLimit)")
                        .font(DS.Fonts.micro).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(width: NotchLayoutMath.compactUsageOverflowWidth)
                        .accessibilityLabel(SetupLocalization.format("%lld more providers in Usage", bundle: .main, Int64(providers.count - NotchLayoutMath.compactUsageLimit)))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

struct NotchUsageView: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject private var store: NotchUsageStore
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var selectedProvider: NotchUsageProvider?
    @State private var resetCreditsRequest = UUID()
    @State private var resetCredits: NotchUsageResetCredits.Observation?
    @State private var isReadingResetCredits = false
    @State private var splitRange = UsageSplitRange.month
    @State private var projectTallies: [NotchUsageProvider: UsageProjectTally] = [:]
    let onDetailChanged: (Bool) -> Void
    let floating: Bool
    let isVisible: Bool
    /// A one-line pill: a small ring per tool and the soonest reset.
    let compact: Bool
    /// The pill sits on light paper (the home's usage note), not a dark pill.
    let onPaper: Bool

    private struct QuotaResetSchedule: Equatable {
        let provider: NotchUsageProvider
        let dates: [Date]
    }

    private var quotaResetSchedule: QuotaResetSchedule? {
        guard isVisible, let provider = selectedProvider,
              store.enabled.contains(provider),
              let dates = store.readings[provider]?.quotaResetDates, !dates.isEmpty else { return nil }
        return QuotaResetSchedule(provider: provider, dates: dates)
    }

    init(companionManager: CompanionManager, store: NotchUsageStore? = nil,
         initialProvider: NotchUsageProvider? = nil, floating: Bool = false, isVisible: Bool = true,
         compact: Bool = false, onPaper: Bool = false, onDetailChanged: @escaping (Bool) -> Void = { _ in }) {
        self.compact = compact
        self.onPaper = onPaper
        self.companionManager = companionManager
        self.store = store ?? .shared
        _selectedProvider = State(initialValue: initialProvider)
        self.onDetailChanged = onDetailChanged
        self.floating = floating
        self.isVisible = isVisible
    }

    private var liveRuns: [AgentRun] { companionManager.agentRuns.filter { !$0.status.isTerminal } }
    private var visibleRuns: [AgentRun] {
        guard let selectedProvider else { return liveRuns }
        return liveRuns.filter {
            (selectedProvider == .codex && $0.executor == .codex)
                || (selectedProvider == .claude && $0.executor == .claudeCode)
        }
    }

    @ViewBuilder
    var body: some View {
        if compact { pill } else { panel }
    }

    private var pill: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let date = timeline.date
            let providers = store.displayedProviders(at: date)
            let summary = Text(pillSummary(providers, date: date))
                .font(DS.Fonts.caption.weight(.medium))
                .foregroundStyle(onPaper ? DS.Colors.paperInk : DS.Colors.textSecondary)
                .monospacedDigit()
            if onPaper {
                // On cream paper the rings' light tracks vanish, so each ring
                // sits on its own dark disc, full size and side by side.
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(providers) { provider in
                            let window = store.headline(provider)
                            ring(provider, window: window, stale: store.quotaIsStale(window, for: provider, at: date),
                                 date: date, size: 26, working: managedActivity(provider).working)
                                .padding(2)
                                .background(Circle().fill(Color.black))
                                .environment(\.colorScheme, .dark)
                        }
                    }
                    summary.lineLimit(2)
                }
            } else {
                HStack(spacing: 7) {
                    HStack(spacing: -4) {
                        ForEach(providers) { provider in
                            let window = store.headline(provider)
                            ring(provider, window: window, stale: store.quotaIsStale(window, for: provider, at: date),
                                 date: date, size: 20, working: managedActivity(provider).working)
                        }
                    }
                    summary.lineLimit(1)
                }
            }
        }
    }

    /// The tool closest to its limit, and when it resets.
    private func pillSummary(_ providers: [NotchUsageProvider], date: Date) -> String {
        let tightest = providers.compactMap { provider -> (NotchUsageProvider, NotchUsageWindow, Double)? in
            guard let window = store.headline(provider), let used = window.usedPercent else { return nil }
            return (provider, window, used)
        }.max { $0.2 < $1.2 }
        guard let (provider, window, _) = tightest else { return SetupLocalization.text("AI usage") }
        return SetupLocalization.format("%@ · %@", bundle: .main, provider.name,
                                        window.detail(remaining: store.showsRemaining))
    }

    private var panel: some View {
        let schedule = quotaResetSchedule
        return VStack(alignment: .leading, spacing: 8) {
            if selectedProvider == nil {
                header
                TimelineView(.periodic(from: .now, by: 30)) { timeline in chips(date: timeline.date) }
            } else {
                header
                TimelineView(.periodic(from: .now, by: 30)) { timeline in
                    if let selectedProvider { providerDetails(selectedProvider, date: timeline.date) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
        .environment(\.layoutDirection, SetupLocalization.isRightToLeft ? .rightToLeft : .leftToRight)
        .onChange(of: store.providers) { _, providers in
            if let selectedProvider, !providers.contains(selectedProvider) { self.selectedProvider = nil }
        }
        .task(id: "\(selectedProvider?.rawValue ?? "")-\(resetCreditsRequest)-\(store.enabled.contains(.codex))-\(isVisible)") { await readResetCredits() }
        .task(id: "\(selectedProvider?.rawValue ?? "")-\(isVisible)") { await readProjectSplit() }
        .task(id: schedule) {
            guard let schedule else { return }
            for reset in schedule.dates {
                while reset > .now {
                    do { try await Task.sleep(for: .seconds(min(86_400, reset.timeIntervalSinceNow))) }
                    catch { return }
                }
                guard !Task.isCancelled, quotaResetSchedule == schedule else { return }
                store.refreshAfterQuotaReset(schedule.provider)
            }
        }
        .onChange(of: selectedProvider != nil, initial: true) { _, showing in onDetailChanged(showing) }
        .onDisappear { onDetailChanged(false) }
    }

    /// Reads the folder split for the open provider now and every five minutes.
    private func readProjectSplit() async {
        guard isVisible, let provider = selectedProvider, let source = Self.splitSource(provider) else { return }
        while !Task.isCancelled {
            let tally = await UsageProjectSplitReader.shared.tally(source)
            guard !Task.isCancelled, selectedProvider == provider else { return }
            projectTallies[provider] = tally
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
        }
    }

    private static func splitSource(_ provider: NotchUsageProvider) -> UsageProjectSplitReader.Source? {
        switch provider {
        case .codex: .codex
        case .claude: .claude
        default: nil
        }
    }

    private func readResetCredits() async {
        guard selectedProvider == .codex, store.enabled.contains(.codex) else {
            resetCredits = nil
            isReadingResetCredits = false
            return
        }
        guard isVisible else {
            isReadingResetCredits = false
            return
        }
        while !Task.isCancelled, selectedProvider == .codex, store.enabled.contains(.codex) {
            isReadingResetCredits = true
            let requestedAt = Date()
            let credits = await store.codexResetCredits()
            guard !Task.isCancelled, selectedProvider == .codex else { return }
            if let credits { resetCredits = .init(credits: credits, date: requestedAt) }
            isReadingResetCredits = false
            let interval: TimeInterval
            if let credits {
                interval = credits.nextExpiration.map { min(120, max(10, $0.timeIntervalSinceNow)) } ?? 120
            } else {
                interval = 300
            }
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
        }
    }

    private var header: some View {
        let external = (selectedProvider.map { store.sessions[$0] ?? [] } ?? store.sessions.values.flatMap { $0 })
            .filter { $0.state != .idle }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if let selectedProvider {
                    Button {
                        withAnimation(CNNotchMotion.respectingReduceMotion(CNNotchMotion.contents, systemReduceMotion || store.reducesMotion)) { self.selectedProvider = nil }
                    } label: {
                        Group {
                            if floating {
                                Image(systemName: "chevron.backward").dsIconHitArea(22)
                            } else {
                                Label(SetupLocalization.text("All providers"), systemImage: "chevron.backward")
                            }
                        }
                        .font(DS.Fonts.caption.weight(.medium))
                    }
                    .buttonStyle(.plain).fixedSize()
                    .help(SetupLocalization.text("All providers"))
                    .accessibilityLabel(SetupLocalization.text("All providers"))
                    .accessibilityIdentifier("usage-back")
                    NotchProviderGlyph(provider: selectedProvider, size: 18, emphasizesBrand: floating)
                        .accessibilityHidden(true)
                    Text(selectedProvider.name).font(DS.Fonts.control).lineLimit(1)
                        .layoutPriority(1)
                } else {
                    Text(SetupLocalization.text("AI usage")).font(DS.Fonts.control)
                }
                if !floating { headerActivity(external) }
                Spacer(minLength: 0)
                Button {
                    if let selectedProvider {
                        store.refresh(selectedProvider)
                        if selectedProvider == .codex { resetCreditsRequest = UUID() }
                    } else { store.refresh() }
                } label: { Image(systemName: "arrow.clockwise").dsIconHitArea(22) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(selectedProvider.map { SetupLocalization.format("Refresh %@ usage", bundle: .main, $0.name) } ?? SetupLocalization.text("Refresh usage"))
                    .accessibilityLabel(SetupLocalization.text("Refresh usage"))
                Button { companionManager.openDesktopWindow(section: .notch) } label: { Image(systemName: "plus").dsIconHitArea(22) }
                    .buttonStyle(.plain).help(SetupLocalization.text("Add or manage usage sources")).foregroundStyle(.secondary)
                    .accessibilityLabel(SetupLocalization.text("Manage usage sources"))
            }
            if floating, !visibleRuns.isEmpty || !external.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { headerActivity(external) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 3) { headerActivity(external) }
                }
            }
        }
    }

    @ViewBuilder
    private func headerActivity(_ external: [CNAgentSession]) -> some View {
        if !visibleRuns.isEmpty {
            let needsUser = visibleRuns.contains { $0.status.needsUser }
            Button { companionManager.openDesktopWindow(section: .chat) } label: {
                Text(needsUser ? SetupLocalization.text("Needs you") :
                    SetupLocalization.format("%lld active", bundle: .main, Int64(visibleRuns.count)))
                    .font(DS.Fonts.micro)
                    .foregroundStyle(needsUser ? DS.Colors.warningText : .secondary)
            }.buttonStyle(.plain).help(SetupLocalization.text("Open HeyMate agent work"))
        }
        if !external.isEmpty {
            Text(externalActivityLabel(external))
                .font(DS.Fonts.micro).foregroundStyle(.secondary).lineLimit(1)
                .help(SetupLocalization.text("Observed in coding tools. Select a provider ring for session details."))
        }
    }

    private func externalActivityLabel(_ sessions: [CNAgentSession]) -> String {
        if sessions.contains(where: { $0.state == .waiting }) { return SetupLocalization.text("External · needs you") }
        let active = sessions.filter { $0.state == .busy }.count
        return active > 0 ? SetupLocalization.format("External · %lld active", bundle: .main, Int64(active))
            : SetupLocalization.text("External · complete")
    }

    private func ring(_ provider: NotchUsageProvider, window: NotchUsageWindow?, stale: Bool, date: Date, size: CGFloat, working: Bool) -> some View {
        let weekly = store.weeklyWindow(provider)
        let managed = liveRuns.filter { (provider == .codex && $0.executor == .codex) || (provider == .claude && $0.executor == .claudeCode) }.map { run in
            CNAgentSession(id: "heymate.\(run.id)", name: "HeyMate", detail: "Managed agent work",
                           state: run.status.needsUser ? .waiting : .busy, waitingFor: run.status.needsUser ? "Needs you in HeyMate" : nil, since: .distantPast)
        }
        return NotchUsageRing(provider: provider, window: window, stale: stale,
                       weeklyStale: store.quotaIsStale(weekly, for: provider, at: date), size: size, working: working,
                       activity: CNActivitySummary(sessions: (store.sessions[provider] ?? []) + managed),
                       refreshing: store.refreshing.contains(provider), weeklyWindow: weekly,
                       remaining: store.showsRemaining, reducesMotion: store.reducesMotion,
                       blocked: store.isBlocked(provider, at: date), emphasizesBrand: floating)
    }

    private func managedActivity(_ provider: NotchUsageProvider) -> (working: Bool, needsAttention: Bool) {
        let runs = liveRuns.filter { (provider == .codex && $0.executor == .codex) || (provider == .claude && $0.executor == .claudeCode) }
        return (runs.contains { $0.status == .running || $0.status == .planning },
                runs.contains { $0.status.needsUser })
    }

    /// Enabled providers with their latest readings and reset times.
    private func chips(date: Date) -> some View {
        let providers = store.displayedProviders(at: date)
        let layout = floating ? AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
            : AnyLayout(HStackLayout(spacing: 8))
        return ScrollView(floating ? .vertical : .horizontal, showsIndicators: floating) {
            layout {
                if providers.isEmpty {
                    Button { companionManager.openDesktopWindow(section: .notch) } label: {
                        Label(SetupLocalization.text("Enable a coding tool to see its usage"), systemImage: "plus.circle")
                            .font(DS.Fonts.caption)
                            .foregroundStyle(DS.Colors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
                ForEach(providers) { provider in
                    let activity = managedActivity(provider)
                    let window = store.headline(provider)
                    let stale = store.quotaIsStale(window, for: provider, at: date)
                    Button {
                        withAnimation(CNNotchMotion.respectingReduceMotion(CNNotchMotion.contents, systemReduceMotion || store.reducesMotion)) { selectedProvider = provider }
                    } label: {
                        HStack(spacing: 7) {
                            ring(provider, window: window, stale: stale, date: date, size: floating ? 30 : 28, working: activity.working)
                                .padding(onPaper ? 2 : 0)
                                .background { if onPaper { Circle().fill(Color.black) } }
                                .environment(\.colorScheme, .dark)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(provider.name).font(DS.Fonts.caption.weight(.medium)).lineLimit(1)
                                Text(chipSubtitle(provider, window: window))
                                    .font(DS.Fonts.caption).monospacedDigit()
                                    .foregroundStyle(activity.needsAttention ? DS.Colors.warningText : .secondary)
                                if let window, window.usedPercent != nil {
                                    Text(NotchUsageResetText.label(window.reportedReset, now: date))
                                        .font(DS.Fonts.micro).monospacedDigit()
                                        .foregroundStyle(stale ? DS.Colors.warningText : .secondary)
                                        .help(window.reportedReset.map { NotchUsageResetText.timestamp($0) } ?? SetupLocalization.text("Provider did not report a reset time"))
                                }
                            }
                            if floating {
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.forward").font(DS.Glyph.small)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, onPaper ? 8 : 5).padding(.horizontal, onPaper ? 11 : 9)
                        .frame(maxWidth: floating ? .infinity : nil, alignment: .leading)
                        .background(onPaper ? Color.white : DS.Colors.notchWellFill, in: RoundedRectangle(cornerRadius: onPaper ? 14 : 12))
                        .overlay { if onPaper { RoundedRectangle(cornerRadius: 14).strokeBorder(DS.Colors.paperRule) } }
                    }
                    .buttonStyle(.plain)
                    .help(SetupLocalization.format("Show %@ usage and reset times", bundle: .main, provider.name))
                    .accessibilityIdentifier("usage-provider-\(provider.rawValue)")
                }
            }
        }
    }

    private func chipSubtitle(_ provider: NotchUsageProvider, window: NotchUsageWindow?) -> String {
        guard let window else { return store.refreshing.contains(provider) ? SetupLocalization.text("Reading…") : SetupLocalization.text("Unavailable") }
        return SetupLocalization.format("%@ · %@", bundle: .main, window.displayTitle(), window.detail(remaining: store.showsRemaining))
    }

    /// "45m", "3h", "2d": short enough to sit beside a percentage.
    static func shortDuration(until end: Date, from start: Date) -> String {
        let minutes = max(Int(end.timeIntervalSince(start) / 60), 1)
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        return hours < 48 ? "\(hours)h" : "\(hours / 24)d"
    }

    /// Claude Code and Codex sign in through HeyMate's own CLI sign-in;
    /// Grok Build signs in inside its app. Usage refreshes once it lands.
    private func signIn(_ provider: NotchUsageProvider) {
        let executor: HeadlessExecutor? = switch provider {
        case .claude: .claudeCode
        case .codex: .codex
        default: nil
        }
        guard let executor else {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.todesktop.230313mzl4w4u92") {
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
        let signIn = companionManager.subscriptionSignIn
        signIn.begin(executor)
        Task { @MainActor in
            for _ in 0..<90 {
                try? await Task.sleep(for: .seconds(2))
                if signIn.executor == executor, signIn.phase.isReady {
                    store.refresh(provider, interactive: true)
                    return
                }
            }
        }
    }

    private func providerDetails(_ provider: NotchUsageProvider, date: Date) -> some View {
        let reading = store.readings[provider]
        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if !store.enabled.contains(provider) {
                    Button(SetupLocalization.format("Connect %@", bundle: .main, provider.name)) { store.setEnabled(true, provider: provider) }
                        .buttonStyle(.plain).font(DS.Fonts.control)
                } else {
                    if let status = store.status[provider] {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(status).font(DS.Fonts.micro).foregroundStyle(DS.Colors.warningText)
                                .fixedSize(horizontal: false, vertical: true)
                            if status == SetupLocalization.format("Sign in to %@", bundle: .main, provider.name) {
                                Button(SetupLocalization.text("Sign in…")) { signIn(provider) }
                                    .buttonStyle(.plain).font(DS.Fonts.caption).foregroundStyle(DS.Colors.accent)
                                    .pointerCursor()
                            }
                            if [.claude, .cursor].contains(provider) && status == SetupLocalization.text("Allow Keychain access to read usage") {
                                Button(SetupLocalization.text("Allow access…")) { store.refresh(provider, interactive: true) }
                                    .buttonStyle(.plain).font(DS.Fonts.caption)
                            }
                        }.frame(width: floating ? nil : 140, alignment: .leading)
                    } else if reading == nil {
                        Text(store.refreshing.contains(provider) ? SetupLocalization.text("Reading usage…") : SetupLocalization.text("Usage unavailable"))
                            .font(DS.Fonts.caption).foregroundStyle(.secondary)
                    } else if reading?.isStale(at: date) == true {
                        Text(SetupLocalization.text("Stale reading")).font(DS.Fonts.caption).foregroundStyle(DS.Colors.warningText)
                    }
                    if let reading, !reading.windows.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(reading.windows) { window in quotaCard(window, provider: provider, date: date) }
                        }
                    }
                    if provider == .codex || provider == .claude { resetCreditsRow(provider) }
                    ForEach(store.sessions[provider] ?? []) { session in sessionRow(session, date: date) }
                    if let tally = projectTallies[provider] { projectSplit(tally, date: date) }
                    ForEach(reading?.runtimeDetails ?? [], id: \.self) { detail in
                        Text(detail).font(DS.Fonts.micro).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityIdentifier("usage-details-\(provider.rawValue)")
    }

    /// What a coding tool is doing now: a state dot, where it runs, and for how long.
    private func sessionRow(_ session: CNAgentSession, date: Date) -> some View {
        let color: Color = switch session.state {
        case .busy: DS.Colors.accent
        case .waiting: DS.Colors.warningText
        case .success, .idle: .secondary
        }
        let elapsed = Self.elapsedText(from: session.since, to: date)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(session.name).font(DS.Fonts.caption.weight(.medium)).lineLimit(1)
                Spacer(minLength: 4)
                Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(SetupLocalization.text(session.state.label)).font(DS.Fonts.micro).foregroundStyle(color)
            }
            HStack(spacing: 6) {
                Text(session.waitingFor ?? session.detail).lineLimit(1)
                Spacer(minLength: 4)
                if let elapsed { Text(elapsed).monospacedDigit() }
            }
            .font(DS.Fonts.micro).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// "now", "17 min", "2 h 5 min", "3 d"; nil for a time in the future.
    static func elapsedText(from start: Date, to now: Date) -> String? {
        let seconds = now.timeIntervalSince(start)
        guard seconds >= 0 else { return nil }
        let minutes = Int(seconds / 60)
        if minutes < 1 { return SetupLocalization.text("now") }
        if minutes < 60 { return SetupLocalization.format("%lld min", Int64(minutes)) }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest == 0 ? SetupLocalization.format("%lld h", Int64(hours))
                : SetupLocalization.format("%lld h %lld min", Int64(hours), Int64(rest))
        }
        return SetupLocalization.format("%lld d", Int64(hours / 24))
    }

    /// Which folders used this tool's tokens, from its logs on this Mac.
    private func projectSplit(_ tally: UsageProjectTally, date: Date) -> some View {
        let shares = tally.shares(splitRange, now: date)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(SetupLocalization.text("Projects")).font(DS.Fonts.caption.weight(.semibold))
                Spacer(minLength: 0)
                ForEach(UsageSplitRange.allCases) { range in
                    Button(SetupLocalization.text(range.title)) { splitRange = range }
                        .buttonStyle(.plain)
                        .font(DS.Fonts.micro.weight(range == splitRange ? .semibold : .regular))
                        .foregroundStyle(range == splitRange ? .primary : .secondary)
                        .accessibilityAddTraits(range == splitRange ? .isSelected : [])
                }
            }
            if shares.isEmpty {
                Text(SetupLocalization.text("No sessions in this range"))
                    .font(DS.Fonts.micro).foregroundStyle(.secondary)
            }
            ForEach(shares) { share in
                HStack(spacing: 6) {
                    Text(share.otherCount > 0
                         ? SetupLocalization.format("Other (%lld)", Int64(share.otherCount))
                         : share.name)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(share.percent)%").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(DS.Fonts.micro)
                .help(SetupLocalization.format("%@ tokens", share.tokens.formatted(.number.notation(.compactName))))
            }
        }
        .padding(.top, 4)
        .help(SetupLocalization.text("Read from this tool’s session logs on this Mac"))
    }

    private func quotaCard(_ window: NotchUsageWindow, provider: NotchUsageProvider, date: Date) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(window.displayTitle())
                .font(DS.Fonts.caption.weight(.semibold))
            Text(window.detail(remaining: store.showsRemaining))
                .font(DS.Fonts.headline).monospacedDigit()
            if let fraction = window.fraction {
                ProgressView(value: store.showsRemaining ? 1 - fraction : fraction)
                    .tint(provider.tint)
                    .accessibilityHidden(true)
            }
            if let reset = window.reportedReset {
                Text(NotchUsageResetText.label(reset, now: date))
                    .font(DS.Fonts.caption)
                    .foregroundStyle(window.hasReset(at: date) ? DS.Colors.warningText : .secondary)
                Text(NotchUsageResetText.timestamp(reset))
                    .font(DS.Fonts.micro).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if window.usedPercent != nil {
                Text(SetupLocalization.text("Reset time unavailable")).font(DS.Fonts.micro).foregroundStyle(.secondary)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(onPaper ? Color.white : DS.Colors.notchWellFill, in: RoundedRectangle(cornerRadius: 12))
    }

    private func resetCreditsRow(_ provider: NotchUsageProvider) -> some View {
        let summary = store.readings[provider].flatMap { reading in
            reading.resetCreditsSummary.map { NotchUsageResetCredits.Observation(credits: $0, date: reading.fetchedAt) }
        }
        let observedCredits = NotchUsageResetCredits.current(detail: provider == .codex ? resetCredits : nil, summary: summary, now: .now)
        return VStack(alignment: .leading, spacing: 4) {
            Label(SetupLocalization.text("Available resets"), systemImage: "arrow.counterclockwise")
                .font(DS.Fonts.caption.weight(.semibold))
            if let observedCredits {
                Text(observedCredits.available.formatted(.number.locale(SetupLocalization.locale()))).font(DS.Fonts.headline).monospacedDigit()
                if let expires = observedCredits.nextExpiration {
                    Text(SetupLocalization.format("Next expires %@", bundle: .main, NotchUsageResetText.timestamp(expires)))
                        .font(DS.Fonts.caption).foregroundStyle(.secondary)
                }
            } else if provider == .claude {
                Link(SetupLocalization.text("Check Claude’s Usage settings"), destination: URL(string: "https://claude.ai/settings/usage")!)
                    .font(DS.Fonts.caption)
            } else {
                Text(isReadingResetCredits ? SetupLocalization.text("Checking availability…") : SetupLocalization.text("Availability unavailable"))
                    .font(DS.Fonts.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

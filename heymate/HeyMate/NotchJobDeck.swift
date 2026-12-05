//
//  NotchJobDeck.swift
//  HeyMate
//
//  The notch home's job deck: everything your mates have for you, one card
//  at a time. Questions, sign-ins and stopped work come first, then work
//  that finished in the background, then ideas. The card in the middle is
//  the one you act on; its neighbours hang either side as small tilted
//  notes you can click, scroll to, or reach with the arrow keys.
//

import AppKit
import SwiftUI

// MARK: - Model

nonisolated struct NotchJob: Identifiable, Equatable {
    enum Kind: Equatable {
        case question, signIn, stopped, done, idea

        var badge: String {
            switch self {
            case .question, .signIn: "NEEDS YOU"
            case .stopped: "STOPPED"
            case .done: "DONE"
            case .idea: "IDEA"
            }
        }

        var noteBadge: String {
            switch self {
            case .question, .signIn: "Needs you"
            case .stopped: "Stopped"
            case .done: "Done"
            case .idea: "Idea"
            }
        }

        var needsYou: Bool { self == .question || self == .signIn || self == .stopped }
    }

    enum Source: Equatable {
        case inbox(UUID)
        case work(UUID)
    }

    let id: String
    let kind: Kind
    let source: Source
    let mateID: UUID
    let mateName: String
    let chatID: UUID
    let date: Date
    let statusText: String
    let title: String
    let body: String
    var stats: [(label: String, value: String)] = []
    var reads: String? = nil
    var minutes: Int? = nil
    var deliverable: String? = nil
    /// Answers offered on a question, first is the primary button.
    var choices: [String] = []
    var signInURL: URL? = nil
    var workAction: MateInboxWork.Action? = nil
    var isRecurring = false

    static func == (lhs: NotchJob, rhs: NotchJob) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.title == rhs.title && lhs.body == rhs.body
            && lhs.statusText == rhs.statusText && lhs.choices == rhs.choices
    }

    /// How long finished background work stays on the deck.
    static let doneWindow: TimeInterval = 24 * 3600

    static func jobs(items: [MateInboxItem], work: [MateInboxWork], activeMates: Set<UUID>,
                     seenDone: Set<String>, now: Date = Date()) -> [NotchJob] {
        var needsYou: [NotchJob] = []
        var ideas: [NotchJob] = []
        var askedWork = Set<UUID>()
        for item in items where item.isPendingAttention && activeMates.contains(item.mateID) {
            if let workID = item.workID { askedWork.insert(workID) }
            switch item.kind {
            case .question(let prompt, let defaultAnswer, let options):
                let offered = options.isEmpty ? [defaultAnswer].compactMap { $0 } : options
                needsYou.append(NotchJob(
                    id: item.id.uuidString, kind: .question, source: .inbox(item.id), mateID: item.mateID,
                    mateName: item.mateName, chatID: item.chatID, date: item.createdAt, statusText: "Waiting for you",
                    title: NotchMatesInboxCard.plain(prompt),
                    body: offered.isEmpty ? "Reply in your own words below." : "Pick an answer or reply in your own words.",
                    choices: offered))
            case .signIn(let site, let urlString, let reason, _):
                needsYou.append(NotchJob(
                    id: item.id.uuidString, kind: .signIn, source: .inbox(item.id), mateID: item.mateID,
                    mateName: item.mateName, chatID: item.chatID, date: item.createdAt, statusText: "Needs a sign-in",
                    title: "Sign in to \(site)",
                    body: reason.isEmpty ? "It can carry on once you're signed in." : NotchMatesInboxCard.plain(reason),
                    signInURL: urlString.flatMap(URL.init(string:))))
            case .routineFailed(_, let summary):
                needsYou.append(NotchJob(
                    id: item.id.uuidString, kind: .stopped, source: .inbox(item.id), mateID: item.mateID,
                    mateName: item.mateName, chatID: item.chatID, date: item.createdAt, statusText: "Routine stopped",
                    title: "A routine stopped",
                    body: NotchMatesInboxCard.plain(summary)))
            case .proposal(let proposal):
                ideas.append(NotchJob(
                    id: item.id.uuidString, kind: .idea, source: .inbox(item.id), mateID: item.mateID,
                    mateName: item.mateName, chatID: item.chatID, date: item.createdAt,
                    statusText: proposal.recurrence == nil ? "Has an idea" : "Has a routine idea",
                    title: proposal.title, body: proposal.whyNow,
                    reads: proposal.reads.map { $0.joined(separator: ", ") }.flatMap { $0.isEmpty ? nil : $0 },
                    minutes: proposal.minutes, deliverable: proposal.deliverable, isRecurring: proposal.recurrence != nil))
            case .appliedChange:
                break
            }
        }
        var done: [NotchJob] = []
        for activity in MateInboxTaskActivity.group(work) {
            let current = activity.current
            guard current.background, activeMates.contains(current.mateID), !askedWork.contains(current.id),
                  now.timeIntervalSince(current.updatedAt) < doneWindow else { continue }
            switch current.displayState {
            case .resultReady:
                guard !seenDone.contains(current.id.uuidString) else { continue }
                let result = current.result.map(NotchMatesInboxCard.plain) ?? "Finished. The result is in the chat."
                var job = NotchJob(
                    id: current.id.uuidString, kind: .done, source: .work(current.id), mateID: current.mateID,
                    mateName: current.mateName, chatID: current.chatID, date: current.updatedAt, statusText: "Done",
                    title: current.title, body: String(result.prefix(240)))
                if current.finishedStepCount > 0 { job.stats = [("STEPS", "\(current.finishedStepCount)")] }
                done.append(job)
            case .failed, .stopped:
                guard !seenDone.contains(current.id.uuidString) else { continue }
                let action = current.actions.first { $0 == .retry } ?? current.actions.first { $0 == .resume }
                needsYou.append(NotchJob(
                    id: current.id.uuidString, kind: .stopped, source: .work(current.id), mateID: current.mateID,
                    mateName: current.mateName, chatID: current.chatID, date: current.updatedAt,
                    statusText: current.displayState.title, title: current.title,
                    body: current.lastFailedStep?.failure?.message ?? "It stopped before finishing.",
                    workAction: action))
            default:
                break
            }
        }
        return needsYou.sorted { $0.date > $1.date } + done.sorted { $0.date > $1.date } + ideas.sorted { $0.date > $1.date }
    }

    static func headline(_ jobs: [NotchJob]) -> String {
        guard !jobs.isEmpty else { return "Nothing waiting on you." }
        let waiting = jobs.filter(\.kind.needsYou).count
        let things = jobs.count == 1 ? "1 thing from your mates" : "\(jobs.count) things from your mates"
        return waiting == 0 ? things : "\(things) · \(waiting) need\(waiting == 1 ? "s" : "") you"
    }
}

/// Finished work you have looked at, so it leaves the deck.
@MainActor
enum NotchJobSeen {
    static let key = "notchJobDeck.seenWork"

    static var ids: Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }

    static func mark(_ id: String) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !list.contains(id) else { return }
        list.append(id)
        UserDefaults.standard.set(Array(list.suffix(300)), forKey: key)
    }
}

// MARK: - Placement

/// Where each card sits relative to the one in the middle.
nonisolated struct NotchJobPlacement: Equatable {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var scale: CGFloat = 1
    var rotation: Double = 0
    var opacity: Double = 1
    var z: Double = 10

    static func at(offset: Int, tilt: Double = 6) -> Self {
        let side = CGFloat(offset.signum())
        switch abs(offset) {
        case 0: return Self()
        case 1: return Self(x: side * 318, y: -26, scale: 0.42, rotation: Double(side) * tilt, z: 8)
        case 2: return Self(x: side * 470, y: -38, scale: 0.36, rotation: Double(side) * (tilt + 3), opacity: 0.92, z: 6)
        default: return Self(x: side * 560, y: -40, scale: 0.3, rotation: Double(side) * (tilt + 5), opacity: 0, z: 4)
        }
    }
}

// MARK: - Deck view

struct NotchJobDeck: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var inbox: MateInboxStore = .shared
    @ObservedObject private var heartbeats = MateHeartbeatStore.shared
    var onSeeAllIdeas: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var selectedID: String?
    @State private var seen = NotchJobSeen.ids
    @State private var feedback: String?
    @State private var draft = ""
    @State private var wheelTotal: CGFloat = 0
    @State private var wheelLockedUntil = Date.distantPast
    @State private var hoveringDeck = false
    @State private var wheelMonitor: Any?
    @State private var askedForIdeas = false
    @FocusState private var replyFocused: Bool

    static let cardSize = CGSize(width: 460, height: 280)

    private var activeMates: [Mate] { companionManager.mates.filter { !$0.archived } }

    private var jobs: [NotchJob] {
        NotchJob.jobs(items: inbox.items, work: inbox.work, activeMates: Set(activeMates.map(\.id)), seenDone: seen)
    }

    var body: some View {
        let jobs = jobs
        let index = currentIndex(in: jobs)
        VStack(spacing: 0) {
            header(jobs)
            ZStack(alignment: .top) {
                if jobs.isEmpty {
                    emptyCard
                } else {
                    ForEach(Array(jobs.enumerated()), id: \.element.id) { i, job in
                        let place = NotchJobPlacement.at(offset: i - index)
                        Group {
                            if i == index { centerCard(job) } else { noteCard(job) }
                        }
                        .frame(width: Self.cardSize.width, height: Self.cardSize.height)
                        .background(Self.tint(job.kind))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.5), radius: i == index ? 22 : 13, y: i == index ? 18 : 10)
                        .scaleEffect(place.scale, anchor: .top)
                        .rotationEffect(.degrees(place.rotation), anchor: .top)
                        .offset(x: place.x, y: place.y)
                        .opacity(place.opacity)
                        .zIndex(place.z)
                        .allowsHitTesting(place.opacity > 0)
                        .accessibilityHidden(place.opacity == 0)
                    }
                }
            }
            .frame(height: Self.cardSize.height + 20, alignment: .top)
            .padding(.top, 34)
            .environment(\.colorScheme, .light)
            .onHover { hoveringDeck = $0 }
            .animation(reducesMotion ? nil : .spring(response: 0.42, dampingFraction: 0.82), value: index)
            .animation(reducesMotion ? nil : .easeOut(duration: 0.25), value: jobs.map(\.id))
            Spacer(minLength: 0)
            pager(jobs, index: index)
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { replyFocused ? .ignored : step(-1, in: jobs) }
        .onKeyPress(.rightArrow) { replyFocused ? .ignored : step(1, in: jobs) }
        .onAppear {
            installWheelMonitor()
            askForIdeasIfEmpty(jobs)
        }
        .onDisappear(perform: removeWheelMonitor)
        .accessibilityIdentifier("notch-job-deck")
    }

    // MARK: Header

    private func header(_ jobs: [NotchJob]) -> some View {
        VStack(spacing: 6) {
            Text(NotchUnifiedHome.greetingLine(name: NotchUnifiedHome.firstName, date: .now))
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Color(hex: "#FAFAFA"))
            HStack(spacing: 8) {
                Text(feedback ?? NotchJob.headline(jobs))
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: "#A1A1AA"))
                    .contentTransition(.opacity)
                ideasButton
            }
        }
    }

    private var ideasButton: some View {
        let looking = heartbeats.runningMateID != nil
        return Button(action: findIdeas) {
            HStack(spacing: 4) {
                if looking { ProgressView().controlSize(.mini) } else { Image(systemName: "sparkles") }
                Text(looking ? "Looking…" : "New ideas")
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color(hex: "#D4D4D8"))
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(Color(hex: "#161618")))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .disabled(looking || activeMates.isEmpty || !companionManager.hasCompletedOnboarding)
        .help("Your mates look at what you have open, what they remember and what you asked lately, then suggest work. Uses one turn on your plan.")
        .accessibilityIdentifier("notch-job-deck-ideas")
    }

    private func findIdeas() {
        TodayDeckSound.refresh.play()
        feedback = nil
        guard heartbeats.runningMateID == nil else { return }
        let defaultID = companionManager.mateDirectory.defaultMateID
        let order = activeMates.filter { $0.id == defaultID } + activeMates.filter { $0.id != defaultID }
        var notice: String?
        for mate in order {
            notice = companionManager.runMateHeartbeatNow(mateID: mate.id)
            if notice == nil { return }
        }
        feedback = notice
    }

    /// The first open of the day with nothing on the deck asks once for ideas.
    private func askForIdeasIfEmpty(_ jobs: [NotchJob]) {
        guard !askedForIdeas, jobs.isEmpty, heartbeats.runningMateID == nil,
              companionManager.hasCompletedOnboarding, !activeMates.isEmpty else { return }
        askedForIdeas = true
        findIdeas()
    }

    // MARK: Cards

    static func tint(_ kind: NotchJob.Kind) -> Color {
        switch kind {
        case .done, .idea: Color(hex: "#F5F0E4")
        case .question, .signIn: Color(hex: "#F6EACB")
        case .stopped: Color(hex: "#F3E0E2")
        }
    }

    static func ink(_ kind: NotchJob.Kind) -> Color {
        switch kind {
        case .done: Color(hex: "#15803D")
        case .question, .signIn: Color(hex: "#92400E")
        case .stopped: Color(hex: "#9F1239")
        case .idea: Color(hex: "#3F3F46")
        }
    }

    private func centerCard(_ job: NotchJob) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(job.mateName).fontWeight(.semibold).foregroundStyle(Color(hex: "#151515"))
                Text("· \(job.statusText)").foregroundStyle(Color(hex: "#5E5E63"))
                Text("· ") .foregroundStyle(Color(hex: "#5E5E63"))
                Text(job.date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                    .foregroundStyle(Color(hex: "#5E5E63"))
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(Color.black.opacity(0.045))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.07)).frame(height: 1) }

            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Circle().fill(Self.ink(job.kind)).frame(width: 7, height: 7)
                    Text(job.isRecurring ? "ROUTINE IDEA" : job.kind.badge)
                }
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Self.ink(job.kind))
                Text(job.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color(hex: "#151515"))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(job.body)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(hex: "#4B4B50"))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if !job.stats.isEmpty { stats(job) }
                if job.kind == .idea { ideaFacts(job) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            actions(job)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(job.mateName), \(job.kind.noteBadge): \(job.title)")
    }

    private func stats(_ job: NotchJob) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(job.stats.enumerated()), id: \.offset) { _, stat in
                VStack(alignment: .leading, spacing: 2) {
                    Text(stat.label).font(.system(size: 9, weight: .bold)).tracking(0.7).foregroundStyle(Color(hex: "#5E5E63"))
                    Text(stat.value).font(.system(size: 20, weight: .bold)).monospacedDigit().foregroundStyle(Color(hex: "#151515"))
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.black.opacity(0.14)))
    }

    private func ideaFacts(_ job: NotchJob) -> some View {
        let lands = job.deliverable.map { "you get \($0)" } ?? "result lands in \(job.mateName)'s chat"
        let parts = [job.reads.map { "Reads \($0)" }, job.minutes.map { "about \($0) min" }, lands].compactMap { $0 }
        return Text(parts.joined(separator: " · "))
            .font(.system(size: 11.5))
            .foregroundStyle(Color(hex: "#5E5E63"))
            .lineLimit(1)
    }

    @ViewBuilder
    private func actions(_ job: NotchJob) -> some View {
        HStack(spacing: 8) {
            if job.kind == .question || job.kind == .idea || (job.kind == .stopped && job.workAction == nil) {
                TextField(job.kind == .idea ? "Change something, then press Return" : "Reply, or pick a button", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(hex: "#151515"))
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(Capsule().fill(Color(hex: "#FFFDF7")))
                    .overlay(Capsule().strokeBorder(Color.black.opacity(0.16)))
                    .focused($replyFocused)
                    .onSubmit { reply(to: job) }
                    .accessibilityLabel("Reply to \(job.mateName)")
            } else {
                Spacer(minLength: 0)
            }
            let (primary, secondary) = buttons(for: job)
            if let primary {
                Button(primary.title, action: primary.run).buttonStyle(JobButtonStyle(prominent: true))
            }
            if let secondary {
                Button(secondary.title, action: secondary.run).buttonStyle(JobButtonStyle(prominent: false))
            }
        }
    }

    private struct JobAction {
        let title: String
        let run: () -> Void
    }

    private func buttons(for job: NotchJob) -> (JobAction?, JobAction?) {
        let openChat = JobAction(title: "Open chat") { open(job) }
        switch job.kind {
        case .question:
            if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (JobAction(title: "Send") { reply(to: job) }, nil)
            }
            let first = job.choices.first.map { choice in JobAction(title: choice) { answer(job, with: choice) } }
            let second = job.choices.dropFirst().first.map { choice in JobAction(title: choice) { answer(job, with: choice) } }
            return (first ?? openChat, second ?? (first == nil ? nil : openChat))
        case .signIn:
            let signedIn = JobAction(title: "I signed in") { answer(job, with: "done") }
            if let url = job.signInURL {
                return (JobAction(title: "Open sign-in") { NSWorkspace.shared.open(url) }, signedIn)
            }
            return (signedIn, openChat)
        case .stopped:
            if case .work(let id) = job.source, let action = job.workAction {
                return (JobAction(title: action.title) {
                    act(companionManager.actOnMateInboxWork(id: id, action: action, message: action.title), success: "Started again")
                }, JobAction(title: "Dismiss") { markSeen(job) })
            }
            if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (JobAction(title: "Send") { reply(to: job) }, nil)
            }
            return (openChat, JobAction(title: "Dismiss") { dismiss(job) })
        case .done:
            return (openChat, JobAction(title: "Got it") { markSeen(job) })
        case .idea:
            return (JobAction(title: "Do it") { decide(job, .approve) }, JobAction(title: "Skip") { decide(job, .skip) })
        }
    }

    private func noteCard(_ job: NotchJob) -> some View {
        Button { select(job) } label: {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    Circle().fill(Self.ink(job.kind)).frame(width: 16, height: 16)
                    Text(job.kind.noteBadge)
                }
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(Self.ink(job.kind))
                Text(job.mateName)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Color(hex: "#151515"))
                    .lineLimit(1)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerCursor()
        .accessibilityLabel("Show \(job.mateName): \(job.kind.noteBadge)")
    }

    private var emptyCard: some View {
        let looking = heartbeats.runningMateID != nil
        return VStack(spacing: 10) {
            Image(systemName: looking ? "sparkles" : "checkmark.circle.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(looking ? Color(hex: "#3F3F46") : Color(hex: "#15803D"))
                .symbolEffect(.pulse, isActive: looking && !reducesMotion)
            Text(looking ? "Looking for work to take on" : "All caught up")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Color(hex: "#151515"))
            Text(looking ? "Reading what you have open, what your mates remember and what you asked lately."
                 : "Nothing needs you. Ask for ideas whenever you like.")
                .font(.system(size: 12.5))
                .foregroundStyle(Color(hex: "#4B4B50"))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(width: Self.cardSize.width, height: Self.cardSize.height)
        .background(Self.tint(.idea))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 22, y: 18)
    }

    // MARK: Pager

    private func pager(_ jobs: [NotchJob], index: Int) -> some View {
        HStack(spacing: 4) {
            Button { _ = step(-1, in: jobs) } label: {
                Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)).frame(width: 28, height: 28)
            }
            .buttonStyle(.plain).pointerCursor()
            .disabled(index == 0)
            .accessibilityLabel("Previous card")
            Text(jobs.isEmpty ? "0 of 0" : "\(index + 1) of \(jobs.count)")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .frame(minWidth: 48)
            Button { _ = step(1, in: jobs) } label: {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).frame(width: 28, height: 28)
            }
            .buttonStyle(.plain).pointerCursor()
            .disabled(index >= jobs.count - 1)
            .accessibilityLabel("Next card")
            if jobs.filter({ $0.kind == .idea }).count > 1 {
                Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 16)
                Button(action: onSeeAllIdeas) {
                    Image(systemName: "square.grid.2x2").font(.system(size: 11, weight: .semibold)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain).pointerCursor()
                .help("See all ideas")
                .accessibilityLabel("See all ideas")
            }
        }
        .foregroundStyle(Color(hex: "#D4D4D8"))
        .padding(.horizontal, 4)
        .frame(height: 34)
        .background(Capsule().fill(Color(hex: "#161618")))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notch-job-deck-pager")
    }

    // MARK: Navigation

    private func currentIndex(in jobs: [NotchJob]) -> Int {
        guard let selectedID, let index = jobs.firstIndex(where: { $0.id == selectedID }) else { return 0 }
        return index
    }

    private func select(_ job: NotchJob) {
        guard job.id != selectedID else { return }
        draft = ""
        selectedID = job.id
    }

    @discardableResult
    private func step(_ delta: Int, in jobs: [NotchJob]) -> KeyPress.Result {
        guard !jobs.isEmpty else { return .ignored }
        let next = max(0, min(jobs.count - 1, currentIndex(in: jobs) + delta))
        guard jobs[next].id != jobs[currentIndex(in: jobs)].id else { return .handled }
        select(jobs[next])
        return .handled
    }

    private func installWheelMonitor() {
        guard wheelMonitor == nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard hoveringDeck else { return event }
            let now = Date()
            guard now >= wheelLockedUntil else { return nil }
            let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? -event.scrollingDeltaX : -event.scrollingDeltaY
            wheelTotal += delta
            if abs(wheelTotal) >= 36 {
                step(wheelTotal > 0 ? 1 : -1, in: jobs)
                wheelTotal = 0
                wheelLockedUntil = now.addingTimeInterval(0.38)
            }
            return nil
        }
    }

    private func removeWheelMonitor() {
        if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        wheelMonitor = nil
    }

    // MARK: Acting

    private func open(_ job: NotchJob) {
        if job.kind == .done { markSeen(job) }
        companionManager.openMate(id: job.mateID)
        companionManager.openDesktopWindow(section: .chat)
    }

    private func answer(_ job: NotchJob, with text: String) {
        guard case .inbox(let id) = job.source else { return }
        draft = ""
        act(companionManager.answerMateInboxItem(id: id, answer: text), success: "Sent to \(job.mateName)")
    }

    private func reply(to job: NotchJob) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        switch job.kind {
        case .idea:
            guard case .inbox(let id) = job.source else { return }
            draft = ""
            TodayDeckSound.approve.play()
            let result = companionManager.decideMateProposal(id: id, action: .approve, adjustment: text)
            feedback = result?.receipt ?? "Couldn’t update this idea."
        default:
            answer(job, with: text)
        }
    }

    private func decide(_ job: NotchJob, _ action: MateHeartbeatAction) {
        guard case .inbox(let id) = job.source else { return }
        switch action {
        case .approve: TodayDeckSound.approve.play()
        case .skip: TodayDeckSound.dismiss.play()
        case .adjust: TodayDeckSound.adjust.play()
        }
        let result = companionManager.decideMateProposal(id: id, action: action)
        feedback = result?.receipt ?? "Couldn’t update this idea."
    }

    private func dismiss(_ job: NotchJob) {
        guard case .inbox(let id) = job.source else { return }
        _ = inbox.resolve(id: id, summary: "Dismissed")
        feedback = "Dismissed"
    }

    private func markSeen(_ job: NotchJob) {
        NotchJobSeen.mark(job.id)
        seen.insert(job.id)
    }

    private func act(_ ok: Bool, success: String) {
        feedback = ok ? success : "Couldn’t do that here. Open the chat instead."
    }
}

private struct JobButtonStyle: ButtonStyle {
    let prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(prominent ? Color(hex: "#FAFAFA") : Color(hex: "#151515"))
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Capsule().fill(prominent ? Color(hex: "#151515") : Color(hex: "#FFFDF7")))
            .overlay(Capsule().strokeBorder(Color.black.opacity(prominent ? 0 : 0.16)))
            .offset(y: configuration.isPressed ? 1 : 0)
            .contentShape(Capsule())
            .pointerCursor()
    }
}

//
//  CompanionManager+MateHeartbeat.swift
//  HeyMate
//
//  Runs mate heartbeats on the routine scheduler's tick: picks the one mate
//  that is due and idle, runs one read-only turn in a hidden session (never
//  its visible chat), and files what it proposes in the Inbox. Approve sends
//  the stored prompt as a normal turn in that mate's chat, where approvals
//  and the approval floor apply as usual. The decisions themselves live in
//  MateHeartbeat.swift.
//

import AppKit
import ApplicationServices
import Combine
import EventKit
import Foundation

@MainActor
final class MateHeartbeatStore: ObservableObject {
    static let shared = MateHeartbeatStore()

    @Published private(set) var state = MateHeartbeatState()
    /// The mate whose heartbeat is running now. At most one across mates.
    @Published fileprivate(set) var runningMateID: UUID?
    private let fileURL: URL

    init(fileURL: URL = HeyMateDataDirectory.url.appendingPathComponent("mate-heartbeats.json")) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(MateHeartbeatState.self, from: data) {
            state = decoded
        }
    }

    func mate(_ id: UUID) -> MateHeartbeatMateState { state.mates[id] ?? MateHeartbeatMateState() }

    func update(_ id: UUID, _ change: (inout MateHeartbeatMateState) -> Void) {
        var entry = mate(id)
        change(&entry)
        state.mates[id] = entry
        save()
    }

    func setGlobalEnabled(_ enabled: Bool) {
        state.globalEnabled = enabled
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

extension CompanionManager: MateHeartbeatTicking {
    private static let heartbeatTurnLimit: Duration = .seconds(150)
    private static let mailBundleID = "com.apple.mail"
    private static let calendarBundleID = "com.apple.iCal"
    private static let remindersBundleID = "com.apple.reminders"
    private static var heartbeatClients: [UUID: MateAgentServeConversationClient] = [:]
    private static let heartbeatNotifier = AgentUserNotifier()

    var heartbeatStore: MateHeartbeatStore { MateHeartbeatStore.shared }

    // MARK: Settings

    func isHeartbeatEnabled(for mate: Mate) -> Bool {
        MateHeartbeatEligibility.isEnabled(
            globalEnabled: heartbeatStore.state.globalEnabled,
            override: heartbeatStore.mate(mate.id).enabledOverride,
            archived: mate.archived,
            conductsOthers: mate.conductsOthers,
            hasFolder: mate.folderPath != nil,
            hasConnectedApp: !heartbeatConnectedApps(for: mate).isEmpty
        )
    }

    func setHeartbeatEnabled(_ enabled: Bool, mateID: UUID) {
        heartbeatStore.update(mateID) { $0.enabledOverride = enabled }
        mateRoutineScheduler.schedulesChanged()
    }

    func setHeartbeatsEnabledGlobally(_ enabled: Bool) {
        heartbeatStore.setGlobalEnabled(enabled)
        mateRoutineScheduler.schedulesChanged()
    }

    private func heartbeatConnectedApps(for mate: Mate) -> [String] {
        let composio = composioConnections.connectedSlugs.filter {
            isConnectorSelectionEnabled(Self.chatConnectorSelectionID(forComposioSlug: $0), for: mate)
        }
        let mac = ["apple-calendar", "apple-mail"].filter { heartbeatMacAppConnected($0, for: mate) }
        return composio.sorted() + mac
    }

    private func heartbeatMacAppConnected(_ connectorID: String, for mate: Mate) -> Bool {
        connectorStore.connectionState(for: connectorID).isConnected
            && isConnectorSelectionEnabled(Self.chatConnectorSelectionID(forConnectorID: connectorID), for: mate)
    }

    private func canReadHeartbeatApp(_ connectorID: String, bundleID: String, for mate: Mate) -> Bool {
        heartbeatMacAppConnected(connectorID, for: mate)
            && MateHeartbeatContext.allowsSource(bundleID: bundleID, excluded: excludedAppBundleIds)
    }

    private func canReadHeartbeatReminders(for mate: Mate, manualCheck: Bool) -> Bool {
        MateHeartbeatEligibility.canReadOptInSource(manualCheck: manualCheck, checkInOverride: heartbeatStore.mate(mate.id).enabledOverride)
            && canReadHeartbeatApp("apple-reminders", bundleID: Self.remindersBundleID, for: mate)
    }

    private func heartbeatGoogleAccount(_ slug: String, for mate: Mate, manualCheck: Bool) -> MateHeartbeatGoogleProxy.Account? {
        let policy = ApprovalMode.current(forMateID: mate.id).connectorPolicy(
            connectorStore.record(for: ComposioSessionStore.connectorID).approvalPolicy
        )
        guard MateHeartbeatEligibility.canReadOptInSource(manualCheck: manualCheck, checkInOverride: heartbeatStore.mate(mate.id).enabledOverride),
              !policy.requiresApproval(forRisk: .readOnly),
              isConnectorSelectionEnabled(Self.chatConnectorSelectionID(forComposioSlug: slug), for: mate),
              composioConnections.state(for: slug).isConnected,
              let record = composioConnections.records[slug], !record.connectedAccountID.isEmpty,
              let key = composioConnections.apiKey else { return nil }
        return .init(id: record.connectedAccountID, connectedAt: record.connectedAt,
                     userID: ComposioSessionStore.userID(), apiKey: key)
    }

    /// The person's projects and notes: only for their main agent, only when
    /// they allowed it, and like every opt-in source only in a check-in they
    /// asked for or turned on.
    private func canReadRecentWork(for mate: Mate, manualCheck: Bool) -> Bool {
        mate.conductsOthers && MateHeartbeatProjects.isAllowed
            && MateHeartbeatEligibility.canReadOptInSource(manualCheck: manualCheck, checkInOverride: heartbeatStore.mate(mate.id).enabledOverride)
    }

    // MARK: Tick

    var wantsHeartbeatTicks: Bool {
        !HeyMateDataDirectory.isUnitTestHost && (!mateInbox.queuedProposals.isEmpty || hasEnabledHeartbeats)
    }

    private var hasEnabledHeartbeats: Bool {
        heartbeatStore.state.globalEnabled && mates.contains { isHeartbeatEnabled(for: $0) }
    }

    func heartbeatTick(now: Date, networkUsable: Bool) {
        expireMateProposals(now: now)
        guard networkUsable else { return }
        dispatchQueuedMateProposals()
        guard heartbeatStore.runningMateID == nil else { return }
        // Cheap when nothing changed; a rebuild runs beside the check-ins.
        refreshPersonProfileIfNeeded(now: now)
        guard hasEnabledHeartbeats else { todayOffer.flush(companionManager: self); return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let active = idle < MateHeartbeatSchedule.idleLimit
        for mate in mates where isHeartbeatEnabled(for: mate) {
            let entry = heartbeatStore.mate(mate.id)
            let settings = mateAgentSettings.settings(for: mate.id)
            let due = mate.conductsOthers
                ? MateHeartbeatSchedule.isMorningDue(now: now, lastRunAt: entry.lastRunAt,
                                                     lastUnfinished: MateHeartbeatStatus.isUnfinished(entry.lastStatus),
                                                     userActive: active, calendar: .current,
                                                     quietHours: settings.quietHours,
                                                     maxPerDay: settings.limits.effectiveHeartbeatsPerDay)
                : MateHeartbeatSchedule.isDue(now: now, lastRunAt: entry.lastRunAt,
                                              backedOff: MateHeartbeatFatigue.isBackedOff(entry.records),
                                              userActive: active, calendar: .current,
                                              quietHours: settings.quietHours,
                                              runsToday: mateAgentSettings.today(for: mate.id).heartbeats,
                                              maxPerDay: settings.limits.effectiveHeartbeatsPerDay)
            guard due, !isMateBusyForHeartbeat(mate.id) else { continue }
            startHeartbeat(for: mate, now: now)
            return
        }
        // No mate is due or running: the round is over, so offer it all at once.
        todayOffer.flush(companionManager: self)
    }

    /// "Check now" in settings. Nil when it started, else why not.
    func runMateHeartbeatNow(mateID: UUID) -> String? {
        guard let mate = mates.first(where: { $0.id == mateID && !$0.archived }) else { return "This agent is archived." }
        if heartbeatStore.runningMateID != nil { return "Another check-in is running. Try again in a minute." }
        if isMateBusyForHeartbeat(mateID) { return "\(mate.name) is busy. Try again when it finishes." }
        // Read now, while the person's app is still in front of the notch.
        startHeartbeat(for: mate, now: Date(), manualCheck: true, onScreen: heartbeatScreenLines())
        return nil
    }

    /// The front app, its window title and, for a browser, the page address
    /// without query or fragment. Nothing for HeyMate itself or excluded apps.
    private func heartbeatScreenLines() -> [String]? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let bundleID = app.bundleIdentifier,
              !MateHeartbeatContext.isSystemWindow(bundleID: bundleID, name: app.localizedName),
              MateHeartbeatContext.allowsSource(bundleID: bundleID, excluded: excludedAppBundleIds) else { return nil }
        var lines = ["App: " + (app.localizedName ?? bundleID)]
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var window: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
           let window, CFGetTypeID(window) == AXUIElementGetTypeID() {
            var title: CFTypeRef?
            if AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success,
               let text = title as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append("Window: " + text)
            }
        }
        if let url = AccessibilityBrowserPageURLProvider().currentFrontmostBrowserURL(),
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
           parts.scheme == "https" || parts.scheme == "http" {
            parts.query = nil
            parts.fragment = nil
            parts.user = nil
            parts.password = nil
            if let page = parts.string { lines.append("Page: " + page) }
        }
        return lines
    }

    /// Never while that mate has a turn, job or approval in flight.
    func isMateBusyForHeartbeat(_ mateID: UUID) -> Bool {
        if mateInbox.work.contains(where: { $0.mateID == mateID && $0.state == .running }) { return true }
        if isChatTurnBusy, (currentChat.mateID ?? mateDirectory.defaultMateID) == mateID || liveStateOwnerMateID == mateID {
            return true
        }
        if activeRoutineTurn?.mateID == mateID || activeHandoffMateID == mateID { return true }
        return agentRuns.contains { !$0.status.isTerminal && $0.chatOwner?.mateID == mateID }
    }

    // MARK: The turn

    private func startHeartbeat(for mate: Mate, now: Date, manualCheck: Bool = false, onScreen: [String]? = nil) {
        // Ideas left unanswered are taste too. Without scheduled check-ins no tick
        // retires them, so do it here before this one learns from the record.
        expireMateProposals(now: now)
        let mustPropose = MateHeartbeatContext.mustPropose(manualCheck: manualCheck,
                                                           previousRunAt: heartbeatStore.mate(mate.id).lastRunAt,
                                                           now: now, calendar: .current)
        heartbeatStore.runningMateID = mate.id
        heartbeatStore.update(mate.id) {
            $0.lastRunAt = now
            $0.runCount += 1
            $0.lastStatus = MateHeartbeatStatus.running
        }
        recordMateActivity(.heartbeats, mateID: mate.id)
        HeyMateLog.log("💓 Heartbeat for \(mate.name) started")
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.heartbeatStore.runningMateID = nil }
            if !self.usesConversationClientOverride { await self.awaitConnectorActivation() }
            guard let sourceMate = self.mates.first(where: { $0.id == mate.id && !$0.archived }),
                  manualCheck || self.isHeartbeatEnabled(for: sourceMate) else {
                self.heartbeatStore.update(mate.id) { $0.lastStatus = "Check-in stopped" }
                return
            }
            // The main agent's morning look deals a fresh hand, as Refresh does.
            let isMorningLook = !manualCheck && sourceMate.conductsOthers
            var inputs = self.heartbeatInputs(for: sourceMate, now: now, refresh: manualCheck || isMorningLook)
            inputs.mustPropose = mustPropose
            inputs.isMorningLook = isMorningLook
            inputs.refreshRequested = manualCheck
            inputs.onScreen = manualCheck ? onScreen : nil
            let readsCalendar = self.canReadHeartbeatApp("apple-calendar", bundleID: Self.calendarBundleID, for: sourceMate)
            // Mail is asked only while it is already open: a question would launch it.
            let readsMail = self.canReadHeartbeatApp("apple-mail", bundleID: Self.mailBundleID, for: sourceMate)
                && !NSRunningApplication.runningApplications(withBundleIdentifier: Self.mailBundleID).isEmpty
            let readsReminders = self.canReadHeartbeatReminders(for: sourceMate, manualCheck: manualCheck)
            let readsWork = self.canReadRecentWork(for: sourceMate, manualCheck: manualCheck)
            async let recentWork: MateHeartbeatProjects.Reading? = {
                guard readsWork else { return nil }
                return await Task.detached(priority: .userInitiated) { MateHeartbeatProjects.read(now: now) }.value
            }()
            let googleCalendarAccount = self.heartbeatGoogleAccount(MateHeartbeatGoogleCalendar.toolkitSlug, for: sourceMate, manualCheck: manualCheck)
            let googleTasksAccount = self.heartbeatGoogleAccount(MateHeartbeatGoogleTasks.toolkitSlug, for: sourceMate, manualCheck: manualCheck)
            let gmailAccount = self.heartbeatGoogleAccount(MateHeartbeatGmail.toolkitSlug, for: sourceMate, manualCheck: manualCheck)
            async let googleCalendar: [String]? = {
                guard let googleCalendarAccount else { return nil }
                return await MateHeartbeatGoogleCalendar.eventLines(for: googleCalendarAccount, now: now, calendar: .current)
            }()
            async let googleTasks: MateHeartbeatGoogleTasks.Reading? = {
                guard let googleTasksAccount else { return nil }
                return await MateHeartbeatGoogleTasks.read(for: googleTasksAccount, now: now, timeZone: .current)
            }()
            async let gmail: [String]? = {
                guard let gmailAccount else { return nil }
                return await MateHeartbeatGmail.subjectLines(for: gmailAccount)
            }()
            let (calendar, mail, reminders) = await Task.detached(priority: .utility) {
                let calendar = readsCalendar ? CompanionManager.todayEventTitles(now: now) : nil
                let mail = readsMail ? CompanionManager.unreadMailLines() : nil
                let reminders = readsReminders ? await CompanionManager.dueReminderTitles(now: now) : nil
                return (calendar, mail, reminders)
            }.value
            let (googleCalendarLines, googleTaskReading, gmailLines) = await (googleCalendar, googleTasks, gmail)
            let workReading = await recentWork
            guard let currentMate = self.mates.first(where: { $0.id == mate.id && !$0.archived }),
                  manualCheck || self.isHeartbeatEnabled(for: currentMate) else {
                self.heartbeatStore.update(mate.id) { $0.lastStatus = "Check-in stopped" }
                return
            }
            // The connectors and app exclusions may have changed during the reads.
            if self.canReadHeartbeatApp("apple-calendar", bundleID: Self.calendarBundleID, for: currentMate) {
                inputs.calendarToday = calendar
            }
            if self.canReadHeartbeatApp("apple-mail", bundleID: Self.mailBundleID, for: currentMate) {
                inputs.unreadMail = mail
            }
            if self.canReadHeartbeatReminders(for: currentMate, manualCheck: manualCheck) {
                inputs.dueReminders = reminders
            }
            if self.canReadRecentWork(for: currentMate, manualCheck: manualCheck), workReading?.isEmpty == false {
                inputs.recentWork = workReading
            }
            if let googleCalendarAccount,
               googleCalendarAccount == self.heartbeatGoogleAccount(MateHeartbeatGoogleCalendar.toolkitSlug, for: currentMate, manualCheck: manualCheck) {
                inputs.googleCalendarToday = googleCalendarLines
            }
            if let googleTasksAccount,
               googleTasksAccount == self.heartbeatGoogleAccount(MateHeartbeatGoogleTasks.toolkitSlug, for: currentMate, manualCheck: manualCheck) {
                inputs.googleTasksDue = googleTaskReading
            }
            if let gmailAccount,
               gmailAccount == self.heartbeatGoogleAccount(MateHeartbeatGmail.toolkitSlug, for: currentMate, manualCheck: manualCheck) {
                inputs.unreadGmailSubjects = gmailLines
            }
            let status: String
            do {
                let context = MateHeartbeatContext.render(inputs)
                let maxItems = manualCheck ? MateHeartbeatParser.refreshProposals : MateHeartbeatParser.scheduledProposals
                let reply: String
                do {
                    reply = try await self.runHeartbeatTurn(for: currentMate, context: context, maxItems: maxItems)
                } catch let failure as MateAgentServeSession.Failure where Self.restartsHeartbeatSession(failure) {
                    // A check-in cut short (say, by a restart) leaves its session
                    // waiting to recover a turn it cannot prove. Check-ins carry
                    // their whole context every time, so start a fresh session.
                    HeyMateLog.log("💓 Heartbeat for \(mate.name) starting a fresh session after: \(failure.localizedDescription)")
                    self.restartHeartbeatSession(for: mate.id)
                    reply = try await self.runHeartbeatTurn(for: currentMate, context: context, maxItems: maxItems)
                }
                if let drafts = MateHeartbeatParser.parse(reply) {
                    let filed = self.fileProposals(drafts, for: mate, replacingOpen: manualCheck || isMorningLook, now: Date())
                    status = filed == 0 ? MateHeartbeatStatus.nothing : (filed == 1 ? "Proposed 1 thing" : "Proposed \(filed) things")
                } else {
                    HeyMateLog.log("💓 Heartbeat for \(mate.name) returned malformed output; dropped")
                    status = MateHeartbeatStatus.unreadable
                }
            } catch {
                HeyMateLog.log("💓 Heartbeat for \(mate.name) failed: \(error.localizedDescription)")
                status = MateHeartbeatStatus.failedPrefix + "\(MateHeartbeatText.oneLine(error.localizedDescription, limit: 120))"
            }
            self.heartbeatStore.update(mate.id) { $0.lastStatus = status }
            self.mateRoutineScheduler.schedulesChanged()
            // "Check now" is one mate on request: offer its ideas right away.
            if manualCheck { self.todayOffer.flush(companionManager: self) }
            // Nothing else rebuilds the profile while scheduled check-ins are off.
            self.refreshPersonProfileIfNeeded()
        }
    }

    nonisolated static func restartsHeartbeatSession(_ failure: MateAgentServeSession.Failure) -> Bool {
        switch failure {
        case .replayGap, .submissionUncertain, .cancellationUnconfirmed, .priorWorkRunning: true
        default: false
        }
    }

    private func restartHeartbeatSession(for mateID: UUID) {
        let old = heartbeatStore.mate(mateID).sessionChatID
        Self.heartbeatClients.removeValue(forKey: old)
        heartbeatStore.update(mateID) { $0.sessionChatID = UUID() }
    }

    private func runHeartbeatTurn(for mate: Mate, context: String, maxItems: Int) async throws -> String {
        // The context is complete every time, so an old session only adds old
        // ideas and prompts for the model to repeat.
        restartHeartbeatSession(for: mate.id)
        let chatID = heartbeatStore.mate(mate.id).sessionChatID
        let client = Self.heartbeatClients[chatID] ?? MateAgentServeConversationClient(chatID: chatID)
        Self.heartbeatClients[chatID] = client
        client.preferredBrain = resolvedSessionBrain(forMateID: mate.id)
        client.enabledSkillNames = []
        client.connectorScope = nil
        client.workID = UUID()
        client.isWorkContinuation = false
        client.heartbeatReadRoot = .some(mate.folderPath)
        // Nobody is waiting for a scheduled check-in, so it may think longer.
        client.heartbeatThinksLonger = maxItems == MateHeartbeatParser.scheduledProposals
        client.streamsReplyLive = false
        client.verifyReply = nil
        client.onOpener = nil
        client.onDrawingText = nil
        client.onProgress = nil
        client.seedMessages = []
        // Nothing in a heartbeat may ask the person anything; any request is declined.
        client.onTurnRequest = { _ in nil }
        let system = MateHeartbeatPrompt.system(mateName: mate.name, job: mate.job, soul: mate.soul,
                                                refresh: maxItems > MateHeartbeatParser.scheduledProposals,
                                                isGeneral: mate.conductsOthers)
        let prompt = MateHeartbeatPrompt.turn(context: context, maxItems: maxItems)
        let turn = Task { @MainActor in
            try await client.analyzeImageStreaming(images: [], systemPrompt: system, conversationHistory: [],
                                                   userPrompt: prompt, onTextChunk: { _ in })
        }
        let watchdog = Task { @MainActor in
            try? await Task.sleep(for: Self.heartbeatTurnLimit)
            turn.cancel()
        }
        defer {
            watchdog.cancel()
            client.onTurnRequest = nil
        }
        let (text, _) = try await turn.value
        if let delivery = client.latestDelivery { try? client.acknowledgeDelivery(delivery.id) }
        return text
    }

    // MARK: Context

    private func heartbeatInputs(for mate: Mate, now: Date, refresh: Bool = false) -> MateHeartbeatContext.Inputs {
        // Refresh on the default mate reads every mate's asks from the last
        // month: it hands work to the others, and the Today deck is all of theirs.
        let widens = refresh && mate.id == mateDirectory.defaultMateID
        let mateNames = widens ? Dictionary(mates.filter { !$0.archived }.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }) : nil
        let entry = heartbeatStore.mate(mate.id)
        let memory = mate.folderPath.flatMap {
            try? String(contentsOf: URL(fileURLWithPath: $0).appendingPathComponent("AGENTS.md"), encoding: .utf8)
        }
        let work = mateInbox.work.filter { $0.mateID == mate.id }
        let jobs = MateJobs.runs(for: mate, in: agentRuns, owners: mateRunOwners).filter { !$0.status.isTerminal }
        let failedSince = now.addingTimeInterval(-3 * 24 * 3600)
        let unreadSince = now.addingTimeInterval(-2 * 24 * 3600)
        return MateHeartbeatContext.Inputs(
            mateName: mate.name,
            job: mate.job,
            soul: mate.soul,
            memory: memory,
            folderPath: mate.folderPath,
            folder: MateHeartbeatContext.folderEntries(at: mate.folderPath),
            unfinishedJobs: work.filter { $0.state == .running || $0.state == .needsInput }.map(\.title) + jobs.map(\.title),
            failedJobs: work.filter { ($0.state == .failed || $0.state == .stopped) && $0.updatedAt > failedSince }
                .map { [$0.title, $0.result].compactMap { $0 }.joined(separator: ": ") },
            unansweredItems: mateInbox.pendingItems(forMate: mate.id).compactMap { item in
                switch item.kind {
                case .question(let prompt, _, _): prompt
                case .signIn(let site, _, _, _): "Sign in to \(site)"
                case .routineFailed(_, let summary): "Routine failed: \(summary)"
                case .appliedChange, .proposal: nil
                }
            },
            unreadRoutineResults: mate.unreadCount > 0 ? routines.filter {
                $0.mateID == mate.id && ($0.lastRunAt ?? .distantPast) > unreadSince
            }.map { "\($0.task): \($0.lastStatusMessage ?? "finished")" } : [],
            existingRoutines: routines.filter { $0.mateID == mate.id }.map { "\($0.task) (\($0.schedule.summary))" },
            recentResults: work.filter { $0.state == .resultReady && $0.updatedAt > failedSince }
                .sorted { $0.updatedAt > $1.updatedAt }
                .compactMap { item in item.result.map { "\(item.title): \($0)" } },
            recentProposals: entry.records,
            reactions: heartbeatStore.state.mates.values.flatMap(\.records),
            doNotPropose: MateHeartbeatFatigue.suppressedTitles(entry.records, now: now),
            otherMatesProposals: openProposalsAcrossMates.filter { $0.mateID != mate.id }
                .map { "\($0.mateName): \($0.proposal.title)" },
            profile: personProfile.isEmpty ? nil : personProfile.rendered(),
            personMemory: MateHeartbeatContext.memoryLines(memoryRepository.loadAll(), for: mate.id),
            recentAsks: MateHeartbeatContext.recentAsks(
                in: rememberConversationsEnabled ? chatHistoryStore.loadAll() : [],
                mateID: mate.id, defaultMateID: mateDirectory.defaultMateID,
                excludingChats: Set(heartbeatStore.state.mates.values.map(\.sessionChatID)),
                automatedTexts: routines.map(\.task), allMates: mateNames,
                window: widens ? 30 * 24 * 3600 : MateHeartbeatContext.askWindow, now: now,
                limit: widens ? 20 : MateHeartbeatContext.askLimit),
            runTools: heartbeatRunTools(),
            now: now
        )
    }

    /// Plain names of what an approved run can reach right now.
    private func heartbeatRunTools() -> [String] {
        let native = (ConnectorCatalog.appleNativeConnectors + ConnectorCatalog.localCLIConnectors)
            .filter { connectorStore.connectionState(for: $0.id).isConnected }
            .map(\.displayName)
        let web = composioConnections.states.filter { $0.value.isConnected }.keys
            .map { $0.capitalized + " (via Composio)" }
        let chrome = BrowserBridge.shared.isConnected
            ? "Chrome: the person's open tabs and pages, through the HeyMate extension"
            : "Chrome is NOT connected: no reading or using the person's browser tabs"
        return (native + web).sorted() + ["Files on this Mac, by path", "Web search and public web pages", chrome]
    }

    /// Event titles from now to the end of the day after tomorrow, nothing else.
    nonisolated private static func todayEventTitles(now: Date) -> [String]? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let calendar = Calendar.current
        guard let end = calendar.date(byAdding: .day, value: MateHeartbeatContext.calendarDays,
                                      to: calendar.startOfDay(for: now)) else { return nil }
        let store = EKEventStore()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }
            .prefix(MateHeartbeatContext.listLimit)
            .map { MateHeartbeatContext.dayPrefix($0.startDate, now: now, calendar: calendar) + ($0.isAllDay ? "All day" : formatter.string(from: $0.startDate)) + " · " + ($0.title?.isEmpty == false ? $0.title! : "Untitled") }
    }

    /// Sender and subject of unread messages only. Bodies stay in Mail.
    nonisolated private static func unreadMailLines() -> [String]? {
        guard let output = MacAccountContext.mailRawOutput() else { return nil }
        return MateWakeMail.rows(rawOutput: output).filter(\.unread).prefix(MateHeartbeatContext.listLimit).map(\.summary)
    }

    nonisolated private static func dueReminderTitles(now: Date) async -> [String]? {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess, .authorized: break
        default: return nil
        }
        let calendar = Calendar.current
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return nil }
        let store = EKEventStore()
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: tomorrow, calendars: nil)
        let result: [String]? = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                let lines = reminders.map { list in
                    MateHeartbeatContext.reminderLines(list.compactMap(ReminderPeekMonitor.snapshot).map { ($0.title, $0.dueDate) },
                                                      now: now, calendar: calendar)
                }
                continuation.resume(returning: lines)
            }
        }
        withExtendedLifetime(store) {}
        return result
    }

    // MARK: Proposals

    /// `replacingOpen` is a Refresh or the morning look: its hand takes the place of this mate's
    /// unanswered ideas, except the ones good enough to stay.
    private func fileProposals(_ all: [MateHeartbeatParser.Draft], for mate: Mate, replacingOpen: Bool, now: Date) -> Int {
        let drafts = MateHeartbeatRanking.strong(all)
        if replacingOpen, !drafts.isEmpty {
            for item in mateInbox.pendingItems(forMate: mate.id) {
                guard let proposal = item.proposal, proposal.recurrence == nil,
                      MateHeartbeatRanking.isReplaced(proposal) else { continue }
                _ = mateInbox.resolve(id: item.id, summary: "Replaced", now: now)
                heartbeatStore.update(mate.id) { $0.resolve(item.id, .expired, now: now) }
            }
        }
        let entry = heartbeatStore.mate(mate.id)
        let open = mateInbox.pendingItems(forMate: mate.id)
        let openProposals = (open + mateInbox.queuedProposals.filter { $0.mateID == mate.id })
            .compactMap(\.proposal).map(\.title)
        let busy = open.compactMap { item -> String? in
            if case .question(let prompt, _, _) = item.kind { return prompt }
            return nil
        } + mateInbox.work.filter { $0.mateID == mate.id && ($0.state == .running || $0.state == .needsInput) }.map(\.title)
            + MateJobs.runs(for: mate, in: agentRuns, owners: mateRunOwners).filter { !$0.status.isTerminal }.map(\.title)
        let reactions = heartbeatStore.state.mates.values.flatMap(\.records)
        let kept = MateHeartbeatDedupe.filter(drafts,
            blockedTitles: MateHeartbeatFatigue.suppressedTitles(entry.records, now: now) + openProposals, busyTexts: busy)
            .filter { !MateHeartbeatFatigue.wasRecentlySkipped($0, records: reactions, now: now) }
        let limit = MateHeartbeatParser.maxProposals
        let varied = MateHeartbeatVariety.select(kept, open: openProposalsAcrossMates.map(\.proposal), limit: limit)
        if varied.count < kept.count {
            HeyMateLog.log("💓 Heartbeat for \(mate.name) dropped \(kept.count - varied.count) repeat proposal(s)")
        }
        guard !varied.isEmpty else { return 0 }
        for draft in varied {
            let proposal = MateHeartbeatProposal(id: UUID(), title: draft.title, whyNow: draft.whyNow, prompt: draft.prompt,
                needsApproval: draft.needsApproval, createdAt: now, expiresAt: now.addingTimeInterval(MateHeartbeatProposal.lifetime),
                deliverable: draft.deliverable, source: draft.source, plan: draft.plan, recurrence: draft.recurrence,
                minutes: draft.minutes, reads: draft.reads, topic: draft.topic,
                reason: draft.reason, due: draft.due, score: draft.score, project: draft.project)
            mateInbox.record(MateInboxItem(id: proposal.id, mateID: mate.id, mateName: mate.name, chatID: entry.sessionChatID,
                createdAt: now, resolvedAt: nil, resolutionSummary: nil, kind: .proposal(proposal),
                resumeTaskContext: nil, workID: nil))
            heartbeatStore.update(mate.id) {
                $0.append(MateHeartbeatRecord(id: proposal.id, title: proposal.title, createdAt: now, outcome: .open, topic: proposal.topic))
            }
        }
        Self.heartbeatNotifier.notifyProposals(mateID: mate.id, mateName: mate.name, firstTitle: varied[0].title, count: varied.count)
        // Shown once the round of check-ins ends, with every mate's ideas.
        todayOffer.queue()
        return varied.count
    }

    /// Every unanswered proposal, shown or queued, from any mate.
    var openProposalsAcrossMates: [(mateID: UUID, mateName: String, proposal: MateHeartbeatProposal)] {
        mateInbox.items
            .filter { $0.resolvedAt == nil }
            .compactMap { item in item.proposal.map { (item.mateID, item.mateName, $0) } }
            .filter { !$0.2.isExpired() }
    }

    enum ProposalActionResult {
        case started, queued, adjusted, skipped, cancelled, scheduled

        var receipt: String {
            switch self {
            case .started: "Started"
            case .queued: "Queued"
            case .adjusted: "Draft ready"
            case .skipped: "Skipped"
            case .cancelled: "Cancelled"
            case .scheduled: "Routine scheduled"
            }
        }
    }

    /// The browser only needs to know whether the decision was accepted.
    @discardableResult
    func actOnMateProposal(id: UUID, action: MateHeartbeatAction) -> Bool {
        decideMateProposal(id: id, action: action) != nil
    }

    /// `adjustment` is what the person typed or said under Adjust on the card:
    /// the suggestion starts with that change instead of opening the chat.
    func decideMateProposal(id: UUID, action: MateHeartbeatAction, adjustment: String? = nil) -> ProposalActionResult? {
        let trimmed = adjustment?.trimmingCharacters(in: .whitespacesAndNewlines)
        let change = trimmed?.isEmpty == false ? trimmed : nil
        guard let item = mateInbox.items.first(where: { $0.id == id && $0.resolvedAt == nil }),
              let proposal = item.proposal,
              item.isPendingAttention || (item.isQueuedProposal && action == .skip),
              mates.contains(where: { $0.id == item.mateID && !$0.archived }) else { return nil }
        let outcome: MateHeartbeatRecord.Outcome
        let result: ProposalActionResult
        switch action {
        case .approve:
            guard proposal.recurrence == nil else { return nil }
            let prompt = change.map { proposal.prompt + "\n\nThe person adjusted this before approving it: " + $0 } ?? proposal.prompt
            if mateInbox.queuedProposals.contains(where: { $0.mateID == item.mateID })
                || !startMateProposal(item, prompt: prompt) {
                guard mateInbox.queueProposal(id: id, prompt: change == nil ? nil : prompt) else { return nil }
                mateRoutineScheduler.schedulesChanged()
                HeyMateAnalytics.track(.featureUsed(change == nil ? .ideaApproved : .ideaAdjusted))
                return .queued
            }
            outcome = change == nil ? .approved : .adjusted
            result = .started
        case .adjust:
            guard proposal.recurrence == nil else { return nil }
            openMate(id: item.mateID)
            let existing = (currentChat.draftText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            updateCurrentDraft(existing.isEmpty ? proposal.prompt : "\(existing)\n\(proposal.prompt)")
            openDesktopWindow(section: .chat)
            outcome = .adjusted
            result = .adjusted
        case .skip:
            outcome = .skipped
            result = item.isQueuedProposal ? .cancelled : .skipped
        }
        guard mateInbox.resolve(id: id, summary: item.isQueuedProposal ? "Cancelled" : action.rawValue.capitalized) != nil
        else { return nil }
        heartbeatStore.update(item.mateID) { $0.resolve(id, outcome, now: Date()) }
        switch result {
        case .started, .adjusted:
            HeyMateAnalytics.track(.featureUsed(outcome == .approved ? .ideaApproved : .ideaAdjusted))
        case .skipped:
            HeyMateAnalytics.track(.featureUsed(.ideaSkipped))
        case .queued, .scheduled, .cancelled:
            break
        }
        if item.isQueuedProposal { mateRoutineScheduler.schedulesChanged() }
        return result
    }

    func confirmRecurringMateProposal(_ review: MateProposalScheduleReview) -> ProposalActionResult? {
        let now = Date()
        guard let item = mateInbox.items.first(where: { $0.id == review.proposalID && $0.isPendingAttention }),
              item.proposal?.recurrence != nil,
              mates.contains(where: { $0.id == item.mateID && !$0.archived }),
              let routine = review.routine(mateID: item.mateID, now: now, calendar: .current) else { return nil }
        if let existing = routines.first(where: { $0.id == item.id }) {
            // The routine file may have been committed before the Inbox write.
            // Retrying a decision never replaces its schedule or run history.
            guard existing.mateID == item.mateID else { return nil }
        } else {
            guard mateDirectory.insertProposalRoutine(routine) else { return nil }
            syncMatePublications()
            mateRoutineScheduler.schedulesChanged()
            let chatID = mateChatForInboxAction(mateID: item.mateID)
            postAgentMessage(owner: AgentChatOwner(mateID: item.mateID, chatID: chatID),
                             text: "Routine scheduled from Today.", routineIDs: [routine.id])
        }
        guard mateInbox.resolve(id: item.id, summary: "Routine scheduled", now: now) != nil else { return nil }
        heartbeatStore.update(item.mateID) { $0.resolve(item.id, .approved, now: now) }
        HeyMateAnalytics.track(.featureUsed(.ideaScheduled))
        return .scheduled
    }

    private func startMateProposal(_ item: MateInboxItem, prompt: String) -> Bool {
        guard !isMateBusyForHeartbeat(item.mateID), heartbeatStore.runningMateID != item.mateID else { return false }
        let chatID = mateChatForInboxAction(mateID: item.mateID)
        return resumeMateChatInBackground(mateID: item.mateID, chatID: chatID,
                                         userMessage: prompt, modelPrompt: prompt) {
            // Commit the queue removal before creating a turn so a restart cannot replay it.
            !item.isQueuedProposal || mateInbox.resolve(id: item.id, summary: "Approved") != nil
        }
    }

    private func dispatchQueuedMateProposals() {
        let queued = mateInbox.queuedProposals
        guard !queued.isEmpty else { return }
        var checkedMates = Set<UUID>()
        for item in queued {
            guard let proposal = item.proposal, proposal.recurrence == nil else { continue }
            guard mates.contains(where: { $0.id == item.mateID && !$0.archived }) else {
                if mateInbox.resolve(id: item.id, summary: "Mate unavailable") != nil {
                    heartbeatStore.update(item.mateID) { $0.resolve(item.id, .skipped, now: Date()) }
                }
                continue
            }
            guard checkedMates.insert(item.mateID).inserted, startMateProposal(item, prompt: proposal.prompt) else { continue }
            heartbeatStore.update(item.mateID) { $0.resolve(item.id, .approved, now: Date()) }
        }
        mateRoutineScheduler.schedulesChanged()
    }

    /// Unapproved proposals live a day. Expired ones count toward fatigue.
    func expireMateProposals(now: Date) {
        for item in mateInbox.items where item.resolvedAt == nil && item.proposalQueuedAt == nil {
            guard let proposal = item.proposal, proposal.isExpired(now: now) else { continue }
            _ = mateInbox.resolve(id: item.id, summary: "Expired", now: now)
            heartbeatStore.update(item.mateID) { $0.resolve(item.id, .expired, now: now) }
        }
    }
}

//
//  DriveTakeOverController.swift
//  HeyMate
//
//  Owns a drive from offer to end: idle → offered(goal) → driving(goal,
//  step) → idle. One drive at a time.
//
//  An offer always shows the consent card, whoever asked (Talk, an agent,
//  or the local bridge), and nothing acts until the person presses Take
//  over. While driving, the frame is up, every step is logged, and the
//  person's own mouse, click, or key ends the drive at once. A step cap and
//  a deadline bound every drive.
//

import AppKit
import Combine
import Foundation

enum DriveTakeOverPhase: Equatable {
    case idle
    case offered(goal: String)
    case driving(goal: String, step: Int)

    var name: String {
        switch self {
        case .idle: return "idle"
        case .offered: return "offered"
        case .driving: return "driving"
        }
    }
}

struct DriveTakeOverOutcome: Equatable {
    enum Ending: String, Equatable {
        case completed, returnedToUser, takenBack, declined, failed, cancelled
    }

    let controlID: String
    let goal: String
    let status: DriveStatus
    let ending: Ending
    let steps: Int
    let stepLog: [String]

    /// What Talk says and an agent reads back.
    var report: String {
        var lines = [status.summary]
        if !stepLog.isEmpty {
            lines.append("Steps: " + stepLog.suffix(8).joined(separator: "; "))
        }
        return lines.joined(separator: "\n")
    }
}

/// Picks the next step. The live one is a HeyMate agent session of its own;
/// tests script it.
@MainActor
protocol DriveStepDeciding: AnyObject {
    func decide(systemPrompt: String, prompt: String, images: [(data: Data, label: String)]) async throws -> String
    /// Same as `decide`, and passes the reply so far to `onPartialReply` as
    /// it arrives, so a drive can act on the first finished step early.
    func decide(
        systemPrompt: String, prompt: String, images: [(data: Data, label: String)],
        onPartialReply: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> String
}

extension DriveStepDeciding {
    /// A decider that can't stream hands over the whole reply at the end.
    func decide(
        systemPrompt: String, prompt: String, images: [(data: Data, label: String)],
        onPartialReply: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> String {
        try await decide(systemPrompt: systemPrompt, prompt: prompt, images: images)
    }
}

/// One private agent session per drive, so steps never land in a chat.
@MainActor
final class MateAgentDriveDecider: DriveStepDeciding {
    private let client = MateAgentServeConversationClient(chatID: UUID())

    func decide(systemPrompt: String, prompt: String, images: [(data: Data, label: String)]) async throws -> String {
        try await decide(systemPrompt: systemPrompt, prompt: prompt, images: images, onPartialReply: { _ in })
    }

    func decide(
        systemPrompt: String, prompt: String, images: [(data: Data, label: String)],
        onPartialReply: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> String {
        try await client.analyzeImageStreaming(
            images: images,
            systemPrompt: systemPrompt,
            conversationHistory: [],
            userPrompt: prompt,
            onTextChunk: { partial in onPartialReply(partial) }
        ).text
    }
}

@MainActor
final class DriveTakeOverController: ObservableObject {
    @Published private(set) var phase: DriveTakeOverPhase = .idle

    weak var host: CompanionManager?
    let overlay: DriveTakeOverOverlay
    var permissionPrompt: DriveTakeOverOverlay { overlay }

    private(set) var appBundleID: String?
    /// Until this moment pointer moves are HeyMate's doing, not the person's.
    private(set) var syntheticInputUntil = Date.distantPast
    var manualPointerSince: (CGPoint, Date)? {
        judge.manualPointerSince.map { ($0, judge.userPointerMoveStartedAt ?? Date()) }
    }
    private(set) var lastControlEndedAt = Date.distantPast
    private(set) var controlID = ""
    private(set) var controlStartedAt = Date.distantPast
    /// Held for the life of one drive; a second offer finds it taken.
    private(set) var controlSessionID: String?
    private(set) var controlFinished: DriveTakeOverOutcome?
    private(set) var isStoppingControl: DriveTakeOverOutcome.Ending?
    /// The mate the drive was asked for, when one asked.
    var agentDriveMateName: String?
    private(set) var reclaimedBy: String?
    private(set) var stepLog: [String] = []
    private(set) var recentStepResults: [[String: Any]] = []
    /// The Talk turn that asked for this drive, if any.
    var activeTurnToken: String?
    var turnsAwaitingConsent: [String] = []

    private let makeDriver: () -> any DriveAppDriving
    private let makeDecider: () -> any DriveStepDeciding
    private let pointerDriver: DrivePointerEvaluationDriver
    private let accessibilityTrusted: () -> Bool
    private let requestConsent: (DriveRequest, String) async -> Bool
    private let watchesInput: Bool
    private let captureScreen: () async -> ScreenSnapshot?
    private let settleDelay: Duration
    /// Shared with every other job that clicks or types: a drive holds it
    /// from its first step to its end.
    private let inputLease: InputLease
    private var judge = DriveTakeBackJudge()
    private var driver: (any DriveAppDriving)?
    private var controlLoopTask: Task<DriveTakeOverOutcome, Never>?
    private var outcomes: [String: DriveTakeOverOutcome] = [:]
    private var takeBackReason: ComputerUseTakeBackReason?

    /// Settle time after each action before the next snapshot.
    static let defaultSettleDelay: Duration = .milliseconds(450)
    /// `defaults write <bundle> heymate.drive.fastLaneDisabled -bool YES` turns plans and sums off, for A/B timing.
    static let fastLaneDisabledKey = "heymate.drive.fastLaneDisabled"
    /// `defaults write <bundle> heymate.drive.streamedStepsDisabled -bool YES` turns streamed steps off, for A/B timing.
    static let streamedStepsDisabledKey = "heymate.drive.streamedStepsDisabled"
    /// Between queued presses the next key is already on screen.
    static let plannedSettleDelay: Duration = .milliseconds(120)
    /// How often to look again while the window hasn't changed yet.
    static let changePollInterval: Duration = .milliseconds(100)
    /// Skipped steps in a row, because the target moved or changed between
    /// reading the window and acting, before the drive gives up.
    static let maximumTargetChanges = 3
    /// The person's hand is still on the mouse after pressing Take over.
    static let startGrace: TimeInterval = 1.2

    init(
        overlay: DriveTakeOverOverlay? = nil,
        makeDriver: (() -> any DriveAppDriving)? = nil,
        makeDecider: (() -> any DriveStepDeciding)? = nil,
        pointerDriver: DrivePointerEvaluationDriver? = nil,
        accessibilityTrusted: @escaping () -> Bool = { AccessibilityElementFinder.isAccessibilityTrusted },
        captureScreen: @escaping () async -> ScreenSnapshot? = {
            let screens = (try? await ScreenCapture.allScreens()) ?? []
            return screens.first(where: \.isCursorScreen) ?? screens.first
        },
        settleDelay: Duration = DriveTakeOverController.defaultSettleDelay,
        requestConsent: ((DriveRequest, String) async -> Bool)? = nil,
        watchesInput: Bool = true,
        inputLease: InputLease? = nil
    ) {
        self.inputLease = inputLease ?? .shared
        let overlay = overlay ?? DriveTakeOverOverlay()
        self.overlay = overlay
        self.requestConsent = requestConsent ?? { request, applicationName in
            await overlay.requestConsent(goal: request.goal, applicationName: applicationName, origin: request.origin)
        }
        self.watchesInput = watchesInput
        // Cua's driver when it is installed;
        // HeyMate's own AX driver otherwise.
        self.makeDriver = makeDriver ?? {
            if let executable = CuaDriverClient.installedExecutable { return CuaDriveAppDriver(executable: executable) }
            return DriveAppDriver()
        }
        self.makeDecider = makeDecider ?? {
            guard FastDriveDecider.isAvailable else { return MateAgentDriveDecider() }
            HeyMateLog.log("🚗 Drive: steps on \(FastDriveDecider.model) via the ChatGPT sign-in")
            return FastDriveDecider(fallback: MateAgentDriveDecider())
        }
        self.pointerDriver = pointerDriver ?? DrivePointerEvaluationDriver()
        self.accessibilityTrusted = accessibilityTrusted
        self.captureScreen = captureScreen
        self.settleDelay = settleDelay
    }

    var isBusy: Bool { controlSessionID != nil }

    // MARK: Offering

    /// Starts a drive and returns its identifier at once, for callers that
    /// poll (`/drive/status`). Nil when another drive holds the lease.
    func offer(_ request: DriveRequest) -> String? {
        guard !isBusy else { return nil }
        let identifier = UUID().uuidString
        claimLease(identifier: identifier, request: request)
        controlLoopTask = Task { [weak self] in
            guard let self else {
                return DriveTakeOverOutcome(controlID: identifier, goal: request.goal, status: .cancelled, ending: .cancelled, steps: 0, stepLog: [])
            }
            return await self.drive(request, identifier: identifier)
        }
        return identifier
    }

    /// Offers a drive and waits for it to end.
    func run(_ request: DriveRequest) async -> DriveTakeOverOutcome {
        guard offer(request) != nil, let task = controlLoopTask else {
            return DriveTakeOverOutcome(controlID: "", goal: request.goal,
                status: .blocked(reason: "another drive is already running"), ending: .failed, steps: 0, stepLog: [])
        }
        return await task.value
    }

    func outcome(for identifier: String) -> DriveTakeOverOutcome? { outcomes[identifier] }

    /// Ends the drive in progress. Safe to call at any phase.
    func cancel(controlID identifier: String? = nil) {
        guard isBusy, identifier == nil || identifier == controlID else { return }
        overlay.dismissConsent(answer: false)
        controlLoopTask?.cancel()
    }

    /// The person took the wheel.
    func takeBack(_ reason: ComputerUseTakeBackReason) {
        guard case .driving = phase, takeBackReason == nil else { return }
        takeBackReason = reason
        reclaimedBy = String(describing: reason)
        driver?.userReclaimed = true
        HeyMateLog.log("🖐️ Drive: taken back (\(reason))")
        controlLoopTask?.cancel()
    }

    // MARK: Status

    func status(for identifier: String? = nil) -> [String: Any] {
        if let identifier, identifier != controlID || !isBusy, let finished = outcomes[identifier] {
            return [
                "controlID": identifier,
                "phase": "ended",
                "finished": true,
                "status": finished.status.code,
                "succeeded": finished.status.succeeded,
                "summary": finished.status.summary,
                "report": finished.report,
                "ending": finished.ending.rawValue,
                "steps": finished.steps,
                "stepLog": finished.stepLog,
            ]
        }
        var fields: [String: Any] = [
            "controlID": controlID,
            "phase": phase.name,
            "finished": !isBusy,
            "userReclaimed": driver?.userReclaimed ?? false,
            "syntheticInputUntil": syntheticInputUntil.timeIntervalSince1970,
            "actionLogCount": stepLog.count,
            "stepLog": Array(stepLog.suffix(10)),
        ]
        if case .driving(let goal, let step) = phase {
            fields["goal"] = goal
            fields["step"] = step
        } else if case .offered(let goal) = phase {
            fields["goal"] = goal
        }
        return fields
    }

    // MARK: The drive

    private func claimLease(identifier: String, request: DriveRequest) {
        controlSessionID = identifier
        controlID = identifier
        stepLog = []
        recentStepResults = []
        reclaimedBy = nil
        isStoppingControl = nil
        takeBackReason = nil
        judge = DriveTakeBackJudge()
        appBundleID = request.appBundleID
        phase = .offered(goal: request.goal)
    }

    private func drive(_ request: DriveRequest, identifier: String) async -> DriveTakeOverOutcome {
        var request = request
        request.maxSteps = max(1, min(request.maxSteps, DriveEngine.maximumAllowedSteps))
        var steps = 0
        let status: DriveStatus
        let driver = makeDriver()
        self.driver = driver
        driver.onWillAct = { [weak self] point in self?.overlay.showTarget(point) }

        defer { pointerDriver.stop() }
        do {
            guard accessibilityTrusted() else {
                return finish(identifier: identifier, goal: request.goal, steps: 0,
                    status: .blocked(reason: "HeyMate needs Accessibility permission to drive apps."))
            }
            let target = Self.resolveTarget(request)
            let applicationName = target?.localizedName ?? request.applicationName ?? "the app"
            HeyMateLog.log("🚗 Drive: offered \"\(request.goal)\" in \(applicationName) (\(request.origin))")

            if request.preApproved {
                HeyMateLog.log("🚗 Drive: asked for out loud, no card")
            } else if Self.withinApprovalGrace(origin: request.origin, lastApproval: lastApprovalAt, now: Date()) {
                // One yes covers the follow-up drives of the same task.
                HeyMateLog.log("🚗 Drive: already approved for this task, no card")
            } else {
                guard await requestConsent(request, applicationName) else {
                    return finish(identifier: identifier, goal: request.goal, steps: 0, status: .declined)
                }
            }
            lastApprovalAt = Date()
            try Task.checkCancellation()

            // One acting job at a time: if something else is clicking or
            // typing, this drive stops before it starts rather than act
            // over it.
            guard let lease = await inputLease.acquire(owner: "a drive in \(applicationName)") else {
                return finish(identifier: identifier, goal: request.goal, steps: 0,
                    status: .blocked(reason: "another heyMate task (\(inputLease.holder?.owner ?? "unknown")) is using the mouse and keyboard"))
            }
            defer { inputLease.release(lease) }
            try Task.checkCancellation()

            controlStartedAt = Date()
            syntheticInputUntil = Date().addingTimeInterval(Self.startGrace)
            phase = .driving(goal: request.goal, step: 0)
            overlay.showDrive(goal: request.goal, applicationName: applicationName, maxSteps: request.maxSteps)
            startWatchingForTakeBack()
            guard pointerDriver.isRunning else {
                return finish(identifier: identifier, goal: request.goal, steps: 0,
                    status: .blocked(reason: "HeyMate can't watch the mouse and keyboard, so it won't drive blind. Check Accessibility permission."))
            }

            var processIdentifier: pid_t
            if let target {
                processIdentifier = target.processIdentifier
                Self.bringForward(target)
            } else if let spoken = request.applicationName {
                // "Claude Duet", "claude duet" or a misheard "Cloud Duet":
                // open the installed app whose name is closest.
                let name = InstalledApplications.url(named: spoken)?.deletingPathExtension().lastPathComponent ?? spoken
                overlay.update(step: 0, status: "Opening \(name)")
                syntheticInputUntil = Date().addingTimeInterval(2)
                let opened = try await driver.perform(.openApplication(name), in: Self.emptySnapshot, request: request, screenshot: nil)
                log(.openApplication(name), snapshot: Self.emptySnapshot, outcome: opened)
                guard let launched = Self.runningApplication(named: name) else {
                    return finish(identifier: identifier, goal: request.goal, steps: 0, status: .blocked(reason: "couldn't open \(name)"))
                }
                processIdentifier = launched.processIdentifier
                Self.bringForward(launched)
            } else {
                return finish(identifier: identifier, goal: request.goal, steps: 0, status: .blocked(reason: "no app to drive"))
            }
            try await Task.sleep(for: .milliseconds(350))

            let decider = makeDecider()
            var consecutiveFailures = 0
            var consecutiveTargetChanges = 0
            var lastStepFailed = false
            // Set once the drive clicks by sight, or the model stops for
            // want of a picture: every later step gets a screenshot.
            var clickingBySight = false
            var screenshotRetries = 0
            var plan: DrivePlan?
            let fastLaneEnabled = !UserDefaults.standard.bool(forKey: Self.fastLaneDisabledKey)
            let streamingEnabled = !UserDefaults.standard.bool(forKey: Self.streamedStepsDisabledKey)
            // The reply whose later steps are still to run, and the window it was written for.
            var stream: DriveReplyStream?
            var streamOrigin: DriveSnapshot?
            var streamedFollowUps = 0
            defer { stream?.cancel() }
            var finalStatus: DriveStatus?
            // The window the last action ran on, to see when it has changed.
            var actedOn: DriveSnapshot?
            var expectedTextWatch = DriveEngine.ExpectedTextWatch(request.expectedText)
            // The person's own app notes, read once per drive.
            let personalNotes = AppNotes.personal()

            while steps < request.maxSteps, finalStatus == nil {
                try Task.checkCancellation()
                let timer = StepTimer()
                var latest = await driver.snapshot(processIdentifier: processIdentifier)
                // A just-opened app can take a few seconds to show its first
                // window; no window yet doesn't mean it quit.
                var waited = 0
                while latest == nil, waited < 10, Self.isRunning(processIdentifier) {
                    // Running with no window (Finder showing only the
                    // desktop): ask it to reopen one, as a Dock click does.
                    if waited == 2, !HeyMateDataDirectory.isUnitTestHost,
                       let app = NSRunningApplication(processIdentifier: processIdentifier) {
                        await MacWindowArranger.reopen(app)
                    }
                    try await Task.sleep(for: .milliseconds(300))
                    waited += 1
                    latest = await driver.snapshot(processIdentifier: processIdentifier)
                }
                guard var snapshot = latest else {
                    finalStatus = .blocked(reason: Self.isRunning(processIdentifier)
                        ? "\(applicationName) has no window open"
                        : "\(applicationName) isn't running any more")
                    break
                }
                // Wait for the window to answer the last action instead of a
                // fixed pause: look again soon, and only while it still
                // looks exactly as it did before the action.
                if let before = actedOn, snapshot == before, settleDelay > .zero {
                    let deadline = ContinuousClock.now + settleDelay * 2
                    while snapshot == before, ContinuousClock.now < deadline {
                        try await Task.sleep(for: Self.changePollInterval)
                        guard let again = await driver.snapshot(processIdentifier: processIdentifier) else { break }
                        snapshot = again
                    }
                }
                actedOn = nil
                timer.lap("read window")
                // Something else came to the front (often HeyMate's own chat
                // window): bring the driven app back so the person sees it.
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != processIdentifier,
                   let app = NSRunningApplication(processIdentifier: processIdentifier) {
                    Self.bringForward(app)
                }
                if expectedTextWatch.observe(snapshot) {
                    finalStatus = .successContainsMatched
                    break
                }
                if let expected = plan?.expectedResult, plan?.isEmpty == true {
                    if DriveFastLane.windowShows(expected, in: snapshot) {
                        finalStatus = .done(summary: "The window shows \(expected).")
                        break
                    }
                    plan = nil
                }
                let decision: DriveDecision
                var screenshot: ScreenSnapshot?
                var source = "model"
                if let queued = plan?.labels.first, let element = DriveFastLane.resolve(queued, in: snapshot) {
                    decision = .press(token: element.token)
                    source = plan?.source ?? "plan"
                    plan?.labels.removeFirst()
                } else {
                    if plan?.isEmpty == false { HeyMateLog.log("🚗 Drive: plan dropped, window diverged") }
                    plan = nil
                    // A step the same reply already wrote, carried onto this window.
                    var followUp: DriveDecision?
                    if let pending = stream {
                        if !lastStepFailed, streamedFollowUps < DriveStreamedSteps.maximumFollowUps,
                           let origin = streamOrigin,
                           let text = try await pending.nextObject(),
                           let next = DriveEngine.parseDecision(text),
                           let carried = DriveStreamedSteps.rebase(next, from: origin, onto: snapshot) {
                            followUp = carried
                            streamedFollowUps += 1
                        } else {
                            await pending.stop()
                            stream = nil
                            streamOrigin = nil
                        }
                    }
                    if fastLaneEnabled, followUp == nil, steps == 0, let sum = DriveFastLane.plan(forGoal: request.goal, in: snapshot) {
                        plan = sum
                    }
                    if let followUp {
                        decision = followUp
                        source = "stream"
                        timer.lap("next streamed step")
                    } else if let queued = plan?.labels.first, let element = DriveFastLane.resolve(queued, in: snapshot) {
                        decision = .press(token: element.token)
                        source = "sum"
                        plan?.labels.removeFirst()
                    } else {
                        plan = nil
                        screenshot = snapshot.needsScreenshot(lastStepFailed: lastStepFailed, clickingBySight: clickingBySight)
                            ? await captureScreen() : nil
                        if screenshot != nil { timer.lap("screenshot") }
                        let prompt = DriveEngine.stepPrompt(
                            request: request, snapshot: snapshot, step: steps,
                            history: stepLog, hasScreenshot: screenshot != nil,
                            appNotes: AppNotes.promptSection(
                                bundleID: NSRunningApplication(processIdentifier: processIdentifier)?.bundleIdentifier,
                                applicationName: snapshot.applicationName, personal: personalNotes)
                        )
                        overlay.update(step: steps + 1, status: "Looking")
                        let images = screenshot.map { [(data: $0.imageData, label: $0.label)] } ?? []
                        var reply: String
                        var parsed: DriveDecision?
                        if streamingEnabled {
                            // Act on the first finished step while the rest of the reply is still coming.
                            let fresh = DriveReplyStream(decider: decider, systemPrompt: DriveEngine.systemPrompt, prompt: prompt, images: images)
                            if let first = try await fresh.nextObject(), let decided = DriveEngine.parseDecision(first) {
                                reply = first
                                parsed = decided
                                stream = fresh
                                streamOrigin = snapshot
                                streamedFollowUps = 0
                            } else {
                                reply = try await fresh.wholeReply()
                                parsed = DriveEngine.parseDecision(reply)
                            }
                        } else {
                            reply = try await decider.decide(systemPrompt: DriveEngine.systemPrompt, prompt: prompt, images: images)
                            parsed = DriveEngine.parseDecision(reply)
                        }
                        try Task.checkCancellation()
                        timer.lap("AI answer")
                        if parsed == nil {
                            reply = try await decider.decide(
                                systemPrompt: DriveEngine.systemPrompt,
                                prompt: prompt + "\nYour last reply was not one valid JSON action. Reply with exactly one JSON object.",
                                images: images
                            )
                            parsed = DriveEngine.parseDecision(reply)
                            timer.lap("AI retry")
                        }
                        guard let parsed else {
                            finalStatus = .untrustedAnswer("no valid action in the reply")
                            break
                        }
                        decision = parsed
                        let labels = DriveEngine.parsePlan(reply)
                        plan = (labels.isEmpty || !fastLaneEnabled) ? nil : DrivePlan(labels: labels, expectedResult: nil, source: "plan")
                        if plan != nil, let pending = stream {
                            // A press plan and streamed steps don't mix; the plan wins.
                            await pending.stop()
                            stream = nil
                            streamOrigin = nil
                        }
                    }
                }
                // Stopped for lack of controls with no picture to go on: look
                // again with a screenshot before giving up. Apps that draw their
                // own interface list almost nothing to the accessibility tree.
                if case .blocked = decision, screenshot == nil, screenshotRetries < 2 {
                    screenshotRetries += 1
                    clickingBySight = true
                    HeyMateLog.log("🚗 Drive: stopped without a screenshot, looking again with one")
                    overlay.update(step: steps, status: "Looking at the screen")
                    plan = nil
                    if let pending = stream {
                        await pending.stop()
                        stream = nil
                        streamOrigin = nil
                    }
                    continue
                }
                if case .clickPoint = decision { clickingBySight = true }
                // Every step, whoever chose it, is vetted against the snapshot it will act on.
                if let end = DriveEngine.vet(decision, snapshot: snapshot, request: request, hasScreenshot: screenshot != nil) {
                    finalStatus = end
                    break
                }
                steps += 1
                phase = .driving(goal: request.goal, step: steps)
                let line = DriveEngine.historyLine(for: decision, snapshot: snapshot)
                overlay.update(step: steps, status: line)
                // Held for the whole action: Cua's drag moves the real pointer
                // without HeyMate's event tag. Escape still stops it.
                syntheticInputUntil = .distantFuture
                do {
                    let outcome = try await driver.perform(decision, in: snapshot, request: request, screenshot: screenshot)
                    log(decision, snapshot: snapshot, outcome: outcome)
                    actedOn = snapshot
                    consecutiveFailures = 0
                    consecutiveTargetChanges = 0
                    lastStepFailed = false
                    if case .openApplication(let name) = decision, let opened = Self.runningApplication(named: name) {
                        processIdentifier = opened.processIdentifier
                        Self.bringForward(opened)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let changed as DriveTargetChangedError {
                    // Nothing was clicked or typed. Look at the window again
                    // rather than acting on whatever now sits there.
                    log(decision, snapshot: snapshot, outcome: changed.localizedDescription)
                    HeyMateLog.log("🚗 Drive: \(changed.localizedDescription)")
                    overlay.update(step: steps, status: "That moved, looking again")
                    plan = nil
                    consecutiveTargetChanges += 1
                    if consecutiveTargetChanges >= Self.maximumTargetChanges {
                        finalStatus = .actionFailed("the window kept changing before heyMate could act")
                    }
                } catch {
                    log(decision, snapshot: snapshot, outcome: "failed: \(error.localizedDescription)")
                    consecutiveFailures += 1
                    lastStepFailed = true
                    if consecutiveFailures >= 2 {
                        finalStatus = .actionFailed(error.localizedDescription)
                    }
                }
                timer.lap("act")
                syntheticInputUntil = Date().addingTimeInterval(0.4)
                // A short first look; the next read waits on for a change.
                try await Task.sleep(for: min(settleDelay, actedOn == nil ? settleDelay : Self.plannedSettleDelay))
                timer.lap("wait")
                // One line per step: where its time went, to find slow parts
                // and compare runs (for example with streamed steps on or off).
                HeyMateLog.log("🚗 Drive: step \(steps) via \(source) — \(timer.summary)")
            }
            status = finalStatus ?? .maxSteps
        } catch {
            if let takeBackReason {
                status = .returnedToUser(reason: takeBackReason.summary)
            } else if case .deadline? = deadlineHit {
                status = .deadline
            } else if error is CancellationError {
                status = .cancelled
            } else {
                status = .actionFailed(error.localizedDescription)
            }
        }
        return finish(identifier: identifier, goal: request.goal, steps: steps, status: status)
    }

    private var deadlineHit: DriveStatus?

    private func startWatchingForTakeBack() {
        deadlineHit = nil
        pointerDriver.onInput = { [weak self] input in
            guard let self else { return }
            if let reason = self.judge.observe(input, at: Date(), syntheticInputUntil: self.syntheticInputUntil) {
                HeyMateLog.log("🖐️ Drive: \(input.kind) from the person at \(Int(input.location.x)),\(Int(input.location.y))")
                self.takeBack(reason)
            }
        }
        pointerDriver.onDeadline = { [weak self] in
            guard let self else { return }
            HeyMateLog.log("⏱️ Drive: deadline")
            self.deadlineHit = .deadline
            self.controlLoopTask?.cancel()
        }
        pointerDriver.start(deadlineSeconds: DriveEngine.defaultDeadline, watchInput: watchesInput)
    }

    private func log(_ decision: DriveDecision, snapshot: DriveSnapshot, outcome: String) {
        let line = DriveEngine.historyLine(for: decision, snapshot: snapshot)
        stepLog.append(outcome.isEmpty ? line : "\(line) → \(outcome)")
        recentStepResults.append(["action": line, "result": outcome, "at": Date().timeIntervalSince1970])
    }

    private func finish(identifier: String, goal: String, steps: Int, status: DriveStatus) -> DriveTakeOverOutcome {
        let ending: DriveTakeOverOutcome.Ending
        switch status {
        case .done, .successContainsMatched: ending = .completed
        case .declined: ending = .declined
        case .cancelled, .deadline: ending = .cancelled
        case .returnedToUser where takeBackReason != nil: ending = .takenBack
        case .blocked, .refusedControl, .needsText, .maxSteps, .returnedToUser: ending = .returnedToUser
        case .untrustedAnswer, .actionFailed: ending = .failed
        }
        let outcome = DriveTakeOverOutcome(controlID: identifier, goal: goal, status: status,
                                           ending: ending, steps: steps, stepLog: stepLog)
        pointerDriver.stop()
        overlay.hideDrive()
        overlay.dismissConsent(answer: false)
        outcomes[identifier] = outcome
        controlFinished = outcome
        isStoppingControl = ending
        lastControlEndedAt = Date()
        // Taking the mouse back or saying not now ends the approval; a drive
        // that finished or handed back keeps it for the task's next drive.
        switch ending {
        case .takenBack, .declined, .cancelled: lastApprovalAt = nil
        default: if lastApprovalAt != nil { lastApprovalAt = Date() }
        }
        controlSessionID = nil
        driver = nil
        phase = .idle
        HeyMateLog.log("🚗 Drive: ended \(status.code) after \(steps) step(s): \(status.summary)")
        DriveActionLogStore.append(outcome)
        return outcome
    }

    // MARK: Targets

    private static let emptySnapshot = DriveSnapshot(applicationName: "", processIdentifier: 0, windowTitle: nil, elements: [], visibleStrings: [])

    static func resolveTarget(_ request: DriveRequest) -> NSRunningApplication? {
        let ownBundleID = Bundle.main.bundleIdentifier
        if let bundleID = request.appBundleID,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            return app
        }
        if let name = request.applicationName {
            return runningApplication(named: name)
        }
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.bundleIdentifier != ownBundleID else { return nil }
        return frontmost
    }

    /// Keys go to the frontmost app. The unit-test host leaves the desk alone.
    /// The person should watch the drive happen, so the app comes to the
    /// front. Since macOS 14 a plain `activate()` from HeyMate is only a
    /// request, which macOS ignores while HeyMate's own window is active
    /// (the Take over press makes it so); HeyMate yields first.
    private static func bringForward(_ app: NSRunningApplication) {
        guard !HeyMateDataDirectory.isUnitTestHost else { return }
        if app.isHidden { app.unhide() }
        NSApp.yieldActivation(to: app)
        app.activate(options: [.activateAllWindows])
    }

    /// When the person last said yes to a drive (or a drive they approved
    /// ended); a follow-up drive soon after needs no second card.
    private var lastApprovalAt: Date?
    static let approvalGrace: TimeInterval = 90

    nonisolated static func withinApprovalGrace(origin: String, lastApproval: Date?, now: Date) -> Bool {
        guard ["mate", "voice", "talk"].contains(origin), let lastApproval else { return false }
        return now.timeIntervalSince(lastApproval) <= approvalGrace
    }

    static func isRunning(_ processIdentifier: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: processIdentifier).map { !$0.isTerminated } ?? false
    }

    static func runningApplication(named name: String) -> NSRunningApplication? {
        let wanted = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let exact = apps.first(where: { $0.localizedName?.lowercased() == wanted }) { return exact }
        let names = apps.compactMap(\.localizedName)
        guard let match = InstalledApplications.bestMatch(for: name, in: names) else { return nil }
        return apps.first { $0.localizedName == match }
    }
}

/// Append-only record of every drive, for audit. One JSON line per drive.
enum DriveActionLogStore {
    static var fileURL: URL {
        HeyMateDataDirectory.url.appendingPathComponent("drive-log.jsonl", isDirectory: false)
    }

    static func append(_ outcome: DriveTakeOverOutcome) {
        let record: [String: Any] = [
            "controlID": outcome.controlID,
            "goal": outcome.goal,
            "status": outcome.status.code,
            "summary": outcome.status.summary,
            "ending": outcome.ending.rawValue,
            "steps": outcome.steps,
            "stepLog": outcome.stepLog,
            "endedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: record),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        let url = fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url, options: .atomic)
        }
    }
}

import Foundation

/// Keeps one native chat attached to its own durable MateAgent serve session.
/// Acknowledged submission is not completion; the session verifies the final
/// message and owns interruption before this adapter returns cancellation.
@MainActor
final class MateAgentServeConversationClient: VisionConversationClient {
    var model = "HeyMate agent profile"
    var connectorScope: String?
    var workID: UUID?
    var isWorkContinuation = false
    var preferredBrain: MateAgentServeSession.BrainOverride?
    var enabledSkillNames: [String]?
    /// Continuation turns one task may take (agent settings › Limits).
    var maxContinuations = MateAgentContinuation.maxContinuations
    /// Set for a heartbeat session: the turn runs read-only in the runtime, and
    /// `read` reaches only this folder (the inner nil means no folder at all).
    var heartbeatReadRoot: String??
    /// A heartbeat nobody is waiting for reasons a step longer.
    var heartbeatThinksLonger = false
    var toolsDisabled = false
    /// The mate whose remembered approvals apply to this chat's requests.
    var approvalRuleScope: MateApprovalRuleScope?
    var verifyReply:(@MainActor (String) -> String)?
    /// With `verifyReply` set, text is held until the reply is verified unless
    /// the caller opts in here: a turn that is not about email shows its words
    /// as they arrive, until a draft or send claim appears.
    var streamsReplyLive = false
    /// The one line the agent says before its tools run ("Checking your calendar now.").
    var onOpener: (@MainActor (String) -> Void)?
    /// The reply so far on every delta, even while verifyReply holds the text back: a drawing program is drawn as it
    /// arrives, and it makes no Gmail claim.
    var onDrawingText: (@MainActor (String) -> Void)?

    /// Fresh Macs use the sealed Node packaged with the custom harness.
    static func bridgeRuntime(environment: [String: String], fallback: () -> URL? = {
        HeyMateMCPServer.availableRuntime()?.runtimeURL
    }) -> URL? {
        if let path = environment["HEYMATE_AGENT_RUNTIME_DIR"] {
            let node = URL(fileURLWithPath: path).appendingPathComponent("node")
            if FileManager.default.isExecutableFile(atPath: node.path) { return node }
        }
        return fallback()
    }

    static func connectorInstructions(tools: [String], enabledApps: [String]) -> String {
        guard !tools.isEmpty else {
            return "HeyMate connector status: no connector tools are available for this turn. This does not prove the user's account is disconnected. Report a tool-delivery problem if an enabled integration is requested. Your own registered web tools remain available independently."
        }
        return """
        HeyMate connector status for this turn: enabled apps: \(enabledApps.joined(separator: ", ")).
        HeyMate is attaching a scoped MCP bridge before submitting this request. Available connector tools: \(tools.joined(separator: ", ")).
        Use the registered MCP tools whose names contain COMPOSIO_SEARCH_TOOLS to find each app's actions,
        then COMPOSIO_MULTI_EXECUTE_TOOL to execute them. Search results are capability discovery,
        not proof that an action ran or that an account is authenticated. Check execution results.
        For requested reads and routine reversible changes, call the tool directly. HeyMate handles any
        required approval through the tool. If a call is denied or expires, respect that outcome.
        Never report an app disconnected merely because you cannot find a tool. Distinguish enabled,
        tool delivery, authentication failure and action failure, using actual returned evidence.
        Earlier replies about unavailable integrations are stale; use this turn's tools.
        """
    }

    /// Earlier turns of this chat, newest kept within budget. The harness
    /// imports them once, only into a Pi session that has no history yet, so
    /// chats from before the switch (or after a recovery reset) keep context.
    static func seedRows(messages: [ChatMessage], request: String) -> [JSONValue] {
        var earlier = messages.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if earlier.last?.role == .user, earlier.last?.text == request { earlier.removeLast() }
        var budget = 200_000
        var rows: [JSONValue] = []
        for message in earlier.suffix(60).reversed() {
            let text = String(message.text.prefix(min(8_000, budget)))
            guard !text.isEmpty else { break }
            rows.insert(.object(["role": .string(message.role.rawValue), "content": .string(text)]), at: 0)
            budget -= text.utf8.count
        }
        return rows
    }

    /// Only this turn's words go into the user message. Pi's own session keeps
    /// earlier turns; instructions travel separately as the system prompt.
    static func turnPrompt(request: String, contextNote: String) -> String {
        contextNote.isEmpty ? request : "\(contextNote)\n\n\(request)"
    }
    var onProgress: (@MainActor (String, JSONValue?) -> Void)?
    var onTurnRequest: (@MainActor (MateAgentServeSession.ServerRequest) async -> JSONValue?)?
    /// Native chat messages offered as one-time seed history for the next turn.
    var seedMessages: [ChatMessage] = []
    var onRecoveredResult: (@MainActor (MateAgentServeTurnLedger.Delivery) -> Void)?
    var onRecoveredWorkChanged: (@MainActor (Bool) -> Void)?
    var onRecoveryBlocked: (@MainActor (String?) -> Void)?
    private(set) var latestDelivery: MateAgentServeTurnLedger.Delivery?
    private let chatID: UUID
    private let store: MateAgentChatSessionStore
    private let ledger: MateAgentServeTurnLedger
    private var deliveryProfiles: [UUID: URL] = [:]
    private let configuration: @MainActor () throws -> MateAgentEngineLaunchConfiguration
    private let openSession: @MainActor (MateAgentEngineLaunchConfiguration) async throws -> MateAgentServeSession
    private let respond: @MainActor (MateAgentServeSession.ServerRequest) async -> JSONValue?
    private let withdraw: @MainActor (UUID) -> Void
    private let shutdownOwner: @MainActor () async -> Bool
    private var session: MateAgentServeSession?
    private var activeConfiguration: MateAgentEngineLaunchConfiguration?
    private var turnInFlight = false
    private var waitingTurns: [CheckedContinuation<Void, Never>] = []

    init(chatID: UUID, store: MateAgentChatSessionStore? = nil, ledger: MateAgentServeTurnLedger? = nil,
         configuration: @escaping @MainActor () throws -> MateAgentEngineLaunchConfiguration = {
             try MateAgentEngineConfiguration.load().resolveLaunchConfiguration()
         },
         openSession: @escaping @MainActor (MateAgentEngineLaunchConfiguration) async throws -> MateAgentServeSession = { launch in
             _ = try await MateAgentServeBackend.shared.start(configuration: launch)
             return try MateAgentServeBackend.shared.openSession()
         },
         respond: @escaping @MainActor (MateAgentServeSession.ServerRequest) async -> JSONValue? = {
             await MateAgentServeRequestPresenter.shared.respond(to: $0)
         },
         withdraw: @escaping @MainActor (UUID) -> Void = { MateAgentServeRequestPresenter.shared.withdraw($0) },
         shutdownOwner: @escaping @MainActor () async -> Bool = { await MateAgentServeBackend.shared.shutdown() }) {
        self.chatID = chatID
        self.store = store ?? MateAgentChatSessionStore(root: HeyMateDataDirectory.url.appendingPathComponent("pi-sessions", isDirectory: true))
        self.ledger = ledger ?? MateAgentServeTurnLedger()
        self.configuration = configuration
        self.openSession = openSession
        self.respond = respond
        self.withdraw = withdraw
        self.shutdownOwner = shutdownOwner
    }

    func analyzeImageStreaming(images: [(data: Data, label: String)], systemPrompt: String,
        conversationHistory: [(userPlaceholder: String, assistantResponse: String)], userPrompt: String,
        onTextChunk: @MainActor @Sendable (String) -> Void) async throws -> (text: String, duration: TimeInterval) {
        try await withoutActuallyEscaping(onTextChunk) { chunk in
            try await performTurn(images: images, systemPrompt: systemPrompt, userPrompt: userPrompt, onTextChunk: chunk)
        }
    }

    private func performTurn(images: [(data: Data, label: String)], systemPrompt: String, userPrompt: String,
        recoverOnly: Bool = false,
        onTextChunk: @escaping @MainActor @Sendable (String) -> Void) async throws -> (text: String, duration: TimeInterval) {
        try Task.checkCancellation()
        let progress = onProgress
        let turnRequest = onTurnRequest
        // A newer typed turn can arrive while Stop is still confirming the
        // previous interruption. Wait for that owner to finish before reuse.
        while turnInFlight {
            await withCheckedContinuation { waitingTurns.append($0) }
            try Task.checkCancellation()
        }
        turnInFlight = true
        defer {
            turnInFlight = false
            let waiting = waitingTurns
            waitingTurns.removeAll()
            waiting.forEach { $0.resume() }
        }
        let start = Date()
        let launch = try configuration()
        latestDelivery = nil
        let recoveryRecord = try ledger.record(chatID: chatID, profile: launch.profileDirectoryURL)
        if recoveryRecord.needsFreshSession {
            try store.removeSessionID(chatID: chatID, profile: launch.profileDirectoryURL)
            try ledger.confirmSessionReset(chatID: chatID, profile: launch.profileDirectoryURL)
        }
        for delivery in recoveryRecord.deliveries where !delivery.delivered {
            deliveryProfiles[delivery.id] = launch.profileDirectoryURL
            onRecoveredResult?(delivery)
        }
        // Validate the persisted map before starting any backend or remote work.
        let storedID = try store.sessionID(chatID: chatID, profile: launch.profileDirectoryURL)
        // Only a chat with no session yet may be bound to the mate's folder.
        let workspace = try store.workspace(chatID: chatID, mateFolder: storedID == nil ? approvalRuleScope?.folder : nil)
        if activeConfiguration != launch || session?.isUsable != true {
            session?.close()
            session = nil
            activeConfiguration = nil
        }
        var accumulated = ""
        var holdingClaim = false
        func bind(_ active: MateAgentServeSession) {
            active.onTextDelta = { [weak self] delta in
                accumulated += delta
                self?.onDrawingText?(accumulated)
                // Gmail completion claims are held until action receipts are checked. A reply
                // that turns to email mid-stream stops streaming and waits for the check too.
                guard let self else { return }
                if self.verifyReply != nil {
                    // Once a claim shows up the rest of the turn waits for the check.
                    holdingClaim = holdingClaim || MateAgentGmailVerification.makesUnverifiedClaim(accumulated)
                    guard self.streamsReplyLive, !holdingClaim else { return }
                }
                onTextChunk(accumulated)
            }
            active.onProgress = { [weak self] type, payload in
                if type == "agent.opener", case .object(let fields) = payload, case .string(let text) = fields["text"] {
                    // The answer streams fresh after the opener rather than appended to it.
                    accumulated = ""
                    self?.onOpener?(text)
                    progress?(type, payload)
                    return
                }
                progress?(type, payload)
            }
            active.onConnectionState = { state in progress?("connection.\(state)", nil) }
            active.onRequest = { [weak self] request in
                guard let self, !Task.isCancelled else { return nil }
                // A mate's remembered rules answer first (deny wins even in Full access);
                // otherwise the card may offer "Always allow this" for that mate.
                var forwarded = request
                var offeredRule: MateApprovalRule?
                let ruleScope = self.approvalRuleScope.map {
                    MateApprovalRuleScope(mateID: $0.mateID, folder: $0.folder, workingDirectory: workspace)
                }
                if request.method == "approval", let ruleScope, case .object(let params) = request.params {
                    if let answer = MateApprovalRuleGate.answer(params, scope: ruleScope) {
                        progress?("approval.rule", .object(["status": .string(
                            answer == MateApprovalRuleGate.allowOnce() ? "allowed" : "denied")]))
                        return answer
                    }
                    if let (offered, rule) = MateApprovalRuleGate.offer(params, scope: ruleScope) {
                        forwarded = MateAgentServeSession.ServerRequest(localID: request.localID, id: request.id,
                            method: request.method, sessionID: request.sessionID, params: .object(offered))
                        offeredRule = rule
                    }
                }
                progress?("request.\(request.method)", request.params)
                let response = if let turnRequest { await turnRequest(forwarded) } else { await self.respond(forwarded) }
                if let offeredRule, let ruleScope {
                    MateApprovalRuleGate.remember(response, rule: offeredRule, mateID: ruleScope.mateID)
                }
                return response
            }
            active.onRequestWithdrawn = { [withdraw] id in withdraw(id) }
            active.onRecoveredResult = { [weak self, weak active] result in
                guard let self, let active else { return }
                do {
                    let recovered = MateAgentServeSession.Result(
                        text: MateAgentGmailVerification.checkedReply(result.text, verifiedActions: [:]),
                        status: result.status, completionSequence: result.completionSequence)
                    let delivery = try self.ledger.complete(chatID: self.chatID, profile: launch.profileDirectoryURL,
                        result: recovered, checkpoint: active.checkpoint)
                    self.deliveryProfiles[delivery.id] = launch.profileDirectoryURL
                    self.onRecoveredWorkChanged?(false)
                    self.onRecoveryBlocked?(nil)
                    self.onRecoveredResult?(delivery)
                } catch {
                    self.onRecoveredWorkChanged?(true)
                    progress?("turn.failed", .object(["message": .string(error.localizedDescription)]))
                }
            }
            active.onPromptWillSubmit = { [ledger, chatID] in
                guard let checkpoint = active.checkpoint else { throw MateAgentServeSession.Failure.invalidSession }
                _ = try ledger.begin(chatID: chatID, profile: launch.profileDirectoryURL, checkpoint: checkpoint)
            }
            active.onPromptAccepted = { [ledger, chatID] rowID in
                try ledger.markAccepted(chatID: chatID, profile: launch.profileDirectoryURL, userRowID: rowID)
            }
        }
        var boundSession: MateAgentServeSession?
        defer {
            if let active = boundSession {
                active.onTextDelta = nil
                if !active.hasPriorWorkInProgress {
                    active.onProgress = nil
                    active.onConnectionState = nil
                    active.onRequest = nil
                    active.onRequestWithdrawn = nil
                }
                active.onPromptWillSubmit = nil
                active.onPromptAccepted = nil
            }
        }
        let active: MateAgentServeSession
        if let session {
            active = session
            boundSession = active
            bind(active)
        } else {
            progress?("connection.starting", nil)
            active = try await openSession(launch)
            boundSession = active
            bind(active)
            do {
                let identity: MateAgentServeSession.Identity
                if let storedID {
                    identity = try await active.resume(storedID: storedID, workspace: workspace,
                        checkpoint: recoveryRecord.pending?.startCheckpoint,
                        recoverPendingTurn: recoveryRecord.pending != nil,
                        acceptedUserRowID: recoveryRecord.pending?.userRowID)
                } else {
                    identity = try await active.create(workspace: workspace)
                }
                try store.save(sessionID: identity.storedID, chatID: chatID, profile: launch.profileDirectoryURL)
            } catch {
                active.close()
                if recoveryRecord.pending != nil { onRecoveryBlocked?(error.localizedDescription) }
                throw error
            }
            session = active
            activeConfiguration = launch
        }
        if recoverOnly {
            if active.hasPriorWorkInProgress {
                onRecoveredWorkChanged?(true)
                progress?("recovery.awaiting prior work", nil)
            }
            return ("", Date().timeIntervalSince(start))
        }
        // The current mate persona is resent as the system prompt every turn, so
        // an edited identity applies even to a resumed session.
        let seed = Self.seedRows(messages: seedMessages, request: userPrompt)
        var bridgeName: String?
        var bridgeContextFile: URL?
        defer { if let bridgeContextFile { try? FileManager.default.removeItem(at: bridgeContextFile.deletingLastPathComponent()) } }
        do {
            if let connectorScope {
                guard let runtime = Self.bridgeRuntime(environment: launch.environment), let script = HeyMateMCPServer.seedScript() else {
                    throw MateAgentServeSession.Failure.remoteFailure("Gmail integration is enabled, but the HeyMate MCP bridge needs Node.js or Bun. No Gmail action was executed.")
                }
                // Keep registered Composio action names below providers' 64-character tool-name limit.
                let name = "hm_" + connectorScope.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)
                bridgeName = name
                let contextDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("heymate-bridge-" + connectorScope, isDirectory: true)
                try FileManager.default.createDirectory(at: contextDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let contextFile = contextDirectory.appendingPathComponent("context.json")
                bridgeContextFile = contextFile
                try DetachedAgentSecureFiles.atomicDurableWrite(JSONEncoder().encode(HeyMateMCPServer.childEnvironment()), to: contextFile)
                try await active.attachHeyMateBridge(name: name, command: runtime.path,
                    script: script.path, scope: connectorScope, contextFile: contextFile)
            }
            // One task may span several turns (MateAgentContinuation). Every turn of the
            // chain shares a work ID so the runtime's side-effect ledger refuses to repeat
            // an action an earlier turn of the same task already ran.
            let chainWorkID = workID ?? UUID()
            let rawResult = try await MateAgentContinuation.run(
                startsAsContinuation: isWorkContinuation,
                max: maxContinuations,
                submit: { step in
                    try await active.prompt(
                        text: step.index == 0 ? userPrompt : MateAgentContinuation.prompt,
                        images: step.index == 0 ? images : [], system: systemPrompt, seed: step.index == 0 ? seed : [],
                        brain: preferredBrain, skills: enabledSkillNames,
                        workID: chainWorkID, isWorkContinuation: step.isContinuation,
                        allowsContinuation: step.allowsContinuation,
                        heartbeatReadRoot: heartbeatReadRoot,
                        heartbeatThinksLonger: heartbeatThinksLonger,
                        toolsDisabled: toolsDisabled
                    )
                },
                status: \.status, continues: \.continues,
                paused: { [ledger, chatID] checkpoint, used in
                    // Close the checkpoint turn in the ledger without showing it: the chat keeps
                    // one "still working" state and only the chain's final answer is delivered.
                    let interim = try ledger.complete(chatID: chatID, profile: launch.profileDirectoryURL,
                        result: checkpoint, checkpoint: active.checkpoint)
                    try ledger.markDelivered(interim.id, chatID: chatID, profile: launch.profileDirectoryURL)
                    accumulated = ""
                    holdingClaim = false
                    progress?("turn.continuing", .object(["status": .string("part \(used + 1)")]))
                })
            let result = MateAgentServeSession.Result(text: verifyReply?(rawResult.text) ?? rawResult.text,
                status: rawResult.status, completionSequence: rawResult.completionSequence)
            if let bridgeName { await active.removeHeyMateBridge(name: bridgeName) }
            try Task.checkCancellation()
            guard result.status == "complete" else { throw MateAgentConversationError.stopped(result.status) }
            guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MateAgentConversationError.emptyAnswer }
            let delivery = try ledger.complete(chatID: chatID, profile: launch.profileDirectoryURL, result: result, checkpoint: active.checkpoint)
            deliveryProfiles[delivery.id] = launch.profileDirectoryURL
            latestDelivery = delivery
            progress?("turn.complete", nil)
            return (result.text, Date().timeIntervalSince(start))
        } catch {
            if let bridgeName { await active.removeHeyMateBridge(name: bridgeName) }
            if let failure = error as? MateAgentServeSession.Failure, failure == .priorWorkRunning {
                onRecoveredWorkChanged?(true)
                progress?("recovery.awaiting prior work", nil)
                throw error
            }
            if Task.isCancelled || error is CancellationError {
                let stopped = await active.cancelAndWait()
                if stopped, try ledger.record(chatID: chatID, profile: launch.profileDirectoryURL).pending != nil {
                    let delivery = try ledger.complete(chatID: chatID, profile: launch.profileDirectoryURL,
                        result: .init(text: "This task was stopped before it finished, so nothing was marked done. Ask again to pick it back up.", status: "interrupted"), checkpoint: active.checkpoint)
                    deliveryProfiles[delivery.id] = launch.profileDirectoryURL
                    onRecoveredResult?(delivery)
                }
            }
            // Preserve the durable map for explicit recovery; never create a
            // replacement session silently after an uncertain or failed turn.
            active.close()
            session = nil
            activeConfiguration = nil
            throw error
        }
    }

    /// True while this chat's turn is streaming and can take a follow-up.
    var canSteer: Bool { turnInFlight && session?.canSteer == true }

    func steer(_ text: String, images: [(data: Data, label: String)] = []) async throws {
        guard let session, turnInFlight else { throw MateAgentServeSession.Failure.busy }
        try await session.steer(text: text, images: images)
    }

    /// Holds the running turn's clock while a connector approval card waits on the user.
    func holdTurnClock(_ held: Bool) async {
        guard let session, turnInFlight else { return }
        await session.holdTurnClock(held)
    }

    func acknowledgeDelivery(_ id: UUID) throws {
        guard let profile = deliveryProfiles[id] else { return }
        try ledger.markDelivered(id, chatID: chatID, profile: profile)
        deliveryProfiles.removeValue(forKey: id)
    }

    /// Explicit native recovery action only. Shutdown confirmation precedes
    /// archiving unknown work and rotating this chat's MateAgent session mapping.
    func startNewConversationAfterUnverifiedRecovery() async throws {
        let launch = try configuration()
        guard await shutdownOwner() else { throw MateAgentServeSession.Failure.cancellationUnconfirmed }
        session = nil
        activeConfiguration = nil
        let record = try ledger.record(chatID: chatID, profile: launch.profileDirectoryURL)
        if record.pending != nil {
            let delivery = try ledger.complete(chatID: chatID, profile: launch.profileDirectoryURL,
                result: .init(text: "Earlier task outcome remains unverified. A new HeyMate Agent context was requested after the owned backend stopped. Existing files and native history were retained. Detached external actions are not proven stopped.", status: "unverified"),
                checkpoint: record.checkpoint, startFreshSession: true)
            deliveryProfiles[delivery.id] = launch.profileDirectoryURL
            onRecoveredResult?(delivery)
        }
        try store.removeSessionID(chatID: chatID, profile: launch.profileDirectoryURL)
        try ledger.confirmSessionReset(chatID: chatID, profile: launch.profileDirectoryURL)
        onRecoveredWorkChanged?(false)
        onRecoveryBlocked?(nil)
    }

    /// Restores pending delivery/work when opening a chat; never submits a
    /// model prompt and never invents a user message merely to drive recovery.
    func recoverPendingWork() async throws {
        let launch = try configuration()
        let record = try ledger.record(chatID: chatID, profile: launch.profileDirectoryURL)
        guard record.pending != nil || record.deliveries.contains(where: { !$0.delivered }) else { return }
        if record.pending == nil {
            for delivery in record.deliveries where !delivery.delivered {
                deliveryProfiles[delivery.id] = launch.profileDirectoryURL
                onRecoveredResult?(delivery)
            }
            return
        }
        _ = try await performTurn(images: [], systemPrompt: "", userPrompt: "", recoverOnly: true, onTextChunk: { _ in })
    }

    func stopRecoveredWork() async -> Bool {
        guard let session, session.hasPriorWorkInProgress else { return true }
        let stopped = await session.cancelAndWait()
        if stopped {
            if let launch = activeConfiguration {
                do {
                    if try ledger.record(chatID: chatID, profile: launch.profileDirectoryURL).pending != nil {
                        let delivery = try ledger.complete(chatID: chatID, profile: launch.profileDirectoryURL,
                            result: .init(text: "Earlier HeyMate Agent work was explicitly stopped. No completed outcome is claimed.", status: "interrupted"), checkpoint: session.checkpoint)
                        deliveryProfiles[delivery.id] = launch.profileDirectoryURL
                        onRecoveredResult?(delivery)
                    }
                } catch {
                    onProgress?("turn.failed", .object(["message": .string(error.localizedDescription)]))
                    return false
                }
            }
            onRecoveredWorkChanged?(false)
            self.session = nil
            activeConfiguration = nil
        }
        return stopped
    }
}

nonisolated struct MateAgentActivityEntry: Identifiable, Equatable {
    let id: UUID
    let text: String
    /// Progress lines only matter while the turn runs. A failure, a stop, or
    /// a plain notice stays in the chat afterwards.
    let persistsAfterTurn: Bool

    init(type: String, payload: JSONValue? = nil) {
        id = UUID()
        persistsAfterTurn = type == "turn.failed" || type == "turn.cancelled" || type == "request.expired"
            || type == "request.disconnected" || !type.contains(".")
        let label: String
        switch type {
        case "tool.start": label = "Using tool"
        case "tool.end": label = "Used tool"
        case "connection.starting": label = "Starting HeyMate Agent"
        case "connection.reconnecting": label = "Reconnecting to HeyMate Agent"
        case "connection.connected": label = "HeyMate Agent connected"
        case "request.approval": label = "Waiting for permission"
        case "request.clarify": label = "Waiting for your answer"
        case "request.expired": label = "Permission request expired after 2 minutes; nothing ran"
        case "request.disconnected": label = "Permission request closed because HeyMate lost the agent connection; nothing ran"
        case "turn.complete": label = "HeyMate Agent finished"
        case "turn.continuing": label = "Still working, continuing automatically"
        case "approval.rule": label = "Saved permission applied"
        case "turn.cancelled": label = "HeyMate Agent stopped; unfinished work is not marked complete"
        case "turn.failed": label = "HeyMate Agent could not finish"
        case "agent.thinking": label = "Thinking"
        case "agent.compacting": label = "Condensing earlier conversation"
        case "agent.retrying": label = "Model busy, retrying"
        default: label = type.replacingOccurrences(of: ".", with: " ")
        }
        var detail = ""
        if case .object(let fields) = payload {
            for key in ["title", "tool_name", "name", "status", "message"] {
                if case .string(let value) = fields[key], !value.isEmpty {
                    detail = String(AgentReceiptPrivacy.privateAnswer(value).prefix(240)); break
                }
            }
        }
        text = detail.isEmpty ? label : "\(label): \(detail)"
    }
}

/// Gmail completion is a claim about an external side effect, not model-turn status.
/// Only successful, identified action results qualify. Search/read results do not.
nonisolated enum MateAgentGmailVerification {
    static func verifiedActions(tool: String, arguments: [String: Any], result: String) -> [String: Set<String>] {
        guard let data = result.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        func action(_ slug: String) -> String? {
            let name = slug.uppercased()
            guard name.contains("GMAIL_") else { return nil }
            if name.contains("SEND") { return "send" }
            if name.contains("DRAFT") && (name.contains("CREATE") || name.contains("UPDATE")) { return "draft" }
            return nil
        }
        func identifier(_ value: Any) -> Bool {
            if let object = value as? [String: Any] {
                if object["successful"] as? Bool == false || object["success"] as? Bool == false || object["error"] is String { return false }
                for key in ["id", "draft_id", "message_id", "draftId", "messageId"] {
                    if let id = object[key] as? String, !id.isEmpty { return true }
                }
                return ["data", "response", "message", "draft"].contains { key in object[key].map(identifier) ?? false }
            }
            return false
        }
        func success(_ value: Any) -> Bool {
            guard let object = value as? [String: Any] else { return false }
            guard object["successful"] as? Bool != false, object["success"] as? Bool != false,
                  object["error"] == nil || object["error"] is NSNull else { return false }
            if object["successful"] as? Bool == true || object["success"] as? Bool == true { return identifier(object) }
            return ["response", "result"].contains { key in object[key].map(success) ?? false }
        }
        var requested = Set<String>()
        if action(tool) != nil { requested.insert(tool.uppercased()) }
        if let tools = arguments["tools"] as? [[String: Any]] {
            for entry in tools {
                if let slug = entry["tool_slug"] as? String { requested.insert(slug.uppercased()) }
            }
        }
        var verified: [String: Set<String>] = [:]
        func ids(_ value: Any) -> Set<String> {
            guard let object = value as? [String: Any] else { return [] }
            var found = Set(["draft_id", "draftId", "id", "message_id", "messageId"].compactMap { object[$0] as? String }.filter { !$0.isEmpty }.prefix(1))
            if !found.isEmpty { return found }
            for key in ["data", "response", "message", "draft", "result"] {
                if let nested = object[key] { found.formUnion(ids(nested)) }
            }
            return found
        }
        func visit(_ value: Any) {
            if let object = value as? [String: Any] {
                guard object["successful"] as? Bool != false, object["success"] as? Bool != false else { return }
                if let slug = object["tool_slug"] as? String, requested.contains(slug.uppercased()),
                   let kind = action(slug), success(object) { verified[kind, default: []].formUnion(ids(object)) }
                for key in ["results", "data", "response", "result"] { if let nested = object[key] { visit(nested) } }
            } else if let values = value as? [Any] { values.forEach(visit) }
        }
        visit(json)
        if let kind = action(tool), success(json) { verified[kind, default: []].formUnion(ids(json)) }
        return verified
    }

    /// The same words `checkedReply` treats as an email reply.
    static func mentionsEmail(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return ["gmail", "email", "pitch", "recipient"].contains { lowered.contains($0) }
    }

    /// True when the text so far claims a draft or send that no receipt backs:
    /// such words must not be shown before the reply is checked.
    static func makesUnverifiedClaim(_ text: String) -> Bool {
        mentionsEmail(text) || checkedReply(text, verifiedActions: [:], emailContext: true) != text
    }

    static func checkedReply(_ text: String, verifiedActions: [String: Set<String>], emailContext: Bool = false) -> String {
        // Match affirmative completion language; explicit denials and plans stay intact.
        let normalized = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "*", with: "")
        let draft = #"\b(?:i(?:'ve| have)? (?:created|updated|saved)|(?:both |the |two )?(?:gmail |email )?drafts? (?:are|were|have been) (?:updated|created|saved))\b"#
        let send = #"\b(?:i(?:'ve| have)? (?:sent|emailed)|(?:the |your )?(?:emails?|messages?|pitches?) (?:was|were|has been|have been) sent|sent (?:the |your )?(?:emails?|messages?|pitches?) to)\b"#
        let isEmail = emailContext || mentionsEmail(normalized)
        let mentionsDraft = isEmail && normalized.contains("draft") && normalized.range(of: draft, options: .regularExpression) != nil
        let mentionsSend = isEmail && normalized.range(of: send, options: .regularExpression) != nil
        let requiredCount = normalized.range(of: #"\b(?:both|two|2)\b"#, options: .regularExpression) == nil ? 1 : 2
        if (mentionsDraft && (verifiedActions["draft"]?.count ?? 0) < requiredCount)
            || (mentionsSend && (verifiedActions["send"]?.count ?? 0) < requiredCount) {
            return "I couldn't verify that Gmail completed the requested action. I haven't confirmed any draft update or email send. The draft or sent message needs checking before retrying, to avoid duplicate emails."
        }
        return text
    }
}

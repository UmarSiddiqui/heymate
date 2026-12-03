//
//  CompanionManager+AgentBuilder.swift
//  HeyMate
//
//  Drafting, creating and editing an agent's character: who it is, the
//  habits it keeps, and what it must ask before doing. The habits live in
//  the agent's AGENTS.md, so Claude Code and Codex read the same thing Talk
//  does.
//

import Foundation

extension CompanionManager {
    /// Past this, the builder falls back to the local draft.
    nonisolated static let agentDraftTimeout: Duration = .seconds(25)

    /// Apps every agent can use right now, by the names people know.
    var connectedIntegrationNames: [String] {
        let native = connectorStore.activeConnectors
            .filter { $0.id != ComposioSessionStore.connectorID }
            .map(\.displayName)
        let web = composioConnections.connectedSlugs
            .filter { $0.lowercased() != ComposioSessionStore.connectorID }
            .map { slug in
                ConnectedIntegrations.readableName(
                    composioConnections.records[slug]?.displayName ?? slug, slug: slug
                )
            }
        return (native + web).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    nonisolated static let agentSuggestionTimeout: Duration = .seconds(40)
    /// Tailored suggestions are asked for again after this, even when nothing changed.
    nonisolated static let agentSuggestionMaxAge: TimeInterval = 7 * 24 * 60 * 60
    private static let agentSuggestionSignatureKey = "agentSuggestions.signature"
    private static let agentSuggestionReplyKey = "agentSuggestions.reply"
    private static let agentSuggestionDateKey = "agentSuggestions.date"

    /// What the New agent suggestions are picked from.
    var agentSuggestionSignals: AgentSuggestionSignals {
        let memories = memoryItems
            .filter { $0.kind != .sessionSummary }
            .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
            .prefix(AgentSuggester.maxMemories)
            .map { String($0.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
            .filter { !$0.isEmpty }
        return AgentSuggestionSignals(
            integrations: connectedIntegrationNames,
            memories: personProfile.focusLines + Array(memories),
            existingJobs: mates.filter { !$0.archived }.map(\.job),
            existingNames: mates.map(\.name)
        )
    }

    /// Ready-made agents to offer: picked for this person first, then the
    /// built-ins that fit best.
    var agentOffers: [AgentRecipe] {
        let signals = agentSuggestionSignals
        return AgentSuggester.merged(
            tailored: tailoredAgentRecipes,
            catalog: AgentRecipeCatalog.offers(existingJobs: signals.existingJobs),
            signals: signals
        )
    }

    /// Loads the saved suggestions and asks the selected AI for new ones when
    /// the connected apps or memories changed, or the saved ones are old.
    func refreshAgentSuggestions(now: Date = Date()) {
        // Tests run inside the real app: never read or write its saved picks.
        guard !HeyMateDataDirectory.isHostingTests else { return }
        let signals = agentSuggestionSignals
        guard !signals.isEmpty else {
            tailoredAgentRecipes = []
            return
        }
        let defaults = UserDefaults.standard
        let signature = signals.signature
        if defaults.string(forKey: Self.agentSuggestionSignatureKey) == signature,
           let reply = defaults.string(forKey: Self.agentSuggestionReplyKey) {
            tailoredAgentRecipes = AgentSuggester.parse(reply, existingNames: signals.existingNames)
            if let saved = defaults.object(forKey: Self.agentSuggestionDateKey) as? Date,
               now.timeIntervalSince(saved) < Self.agentSuggestionMaxAge {
                return
            }
        }
        guard !isSuggestingAgents, let client = agentDraftingClient() else { return }
        isSuggestingAgents = true
        let userPrompt = AgentSuggester.userPrompt(signals)
        Task { @MainActor [weak self] in
            let reply: String? = await withTaskGroup(of: String?.self) { group in
                group.addTask { @MainActor in
                    try? await client.analyzeImageStreaming(
                        images: [],
                        systemPrompt: AgentSuggester.systemPrompt,
                        conversationHistory: [],
                        userPrompt: userPrompt,
                        onTextChunk: { _ in }
                    ).text
                }
                group.addTask {
                    try? await Task.sleep(for: Self.agentSuggestionTimeout)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard let self else { return }
            self.isSuggestingAgents = false
            guard let reply else { return }
            let recipes = AgentSuggester.parse(reply, existingNames: signals.existingNames)
            guard !recipes.isEmpty else { return }
            defaults.set(signature, forKey: Self.agentSuggestionSignatureKey)
            defaults.set(reply, forKey: Self.agentSuggestionReplyKey)
            defaults.set(now, forKey: Self.agentSuggestionDateKey)
            self.tailoredAgentRecipes = recipes
        }
    }

    /// Drafts an agent from the person's description with the selected AI.
    /// `usedModel` is false when the local fallback had to stand in.
    func draftAgent(description: String) async -> (draft: AgentDraft, usedModel: Bool) {
        let names = mates.map(\.name)
        let fallback = AgentDrafter.localDraft(description: description, existingNames: names)
        guard let client = agentDraftingClient() else { return (fallback, false) }
        let userPrompt = AgentDrafter.userPrompt(
            description: description,
            connectedIntegrations: connectedIntegrationNames,
            existingNames: names
        )
        let reply: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask { @MainActor in
                try? await client.analyzeImageStreaming(
                    images: [],
                    systemPrompt: AgentDrafter.systemPrompt,
                    conversationHistory: [],
                    userPrompt: userPrompt,
                    onTextChunk: { _ in }
                ).text
            }
            group.addTask {
                try? await Task.sleep(for: Self.agentDraftTimeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let reply, let draft = AgentDrafter.parse(reply, existingNames: names) else {
            return (fallback, false)
        }
        return (draft, true)
    }

    /// Creates the agent, writes its habits to AGENTS.md, and opens its chat
    /// with the first task offered (never sent). A schedule the person chose
    /// in the builder is saved as the agent's first routine.
    @discardableResult
    func createAgent(
        from draft: AgentDraft,
        faceAssetName: String?,
        runs: AgentRunsChoice = .onAsk,
        routineTask: String = "",
        wake: MateWakeKind? = nil,
        wakeMatch: String = "",
        wakeTask: String = ""
    ) -> Mate? {
        let draft = AgentDrafter.sanitized(draft, existingNames: mates.map(\.name))
        let task = draft.firstTask.trimmingCharacters(in: .whitespacesAndNewlines)
        let starter = task.isEmpty ? nil : MateStarterSuggestion(label: "Try the first task", prompt: task)
        guard let mate = createMate(
            name: draft.name,
            job: draft.role,
            soul: draft.personality,
            opensChat: true,
            faceAssetName: faceAssetName,
            starter: starter
        ) else { return nil }
        saveAgentHabits(id: mate.id, howItWorks: draft.howItWorks, asksFirst: draft.asksFirst)
        if let schedule = runs.schedule {
            addRoutine(MateRoutine.scheduled(
                mateID: mate.id,
                task: AgentRecipeCatalog.routineTask(typed: routineTask, draft: draft),
                schedule: schedule,
                now: Date(),
                calendar: .current
            ))
        }
        if let wake {
            setMateWake(mateID: mate.id, kind: wake, match: wakeMatch, task: wakeTask)
        }
        return mates.first { $0.id == mate.id } ?? mate
    }

    /// The habits as the edit sheet shows them.
    func agentHabits(for mate: Mate) -> (howItWorks: [String], asksFirst: [String]) {
        AgentDrafter.split(standing: MateWorkspaceMemory.standingLines(for: mate))
    }

    func saveAgentHabits(id: UUID, howItWorks: [String], asksFirst: [String]) {
        ensureMateFolder(id: id)
        guard let mate = mates.first(where: { $0.id == id }), let path = mate.folderPath else { return }
        let draft = AgentDraft(
            name: mate.name, role: mate.job, personality: mate.soul,
            howItWorks: howItWorks, asksFirst: asksFirst, firstTask: "", integrations: []
        )
        let cleaned = AgentDrafter.sanitized(draft, existingNames: [])
        MateWorkspaceMemory.replaceStanding(
            AgentDrafter.standingLines(for: cleaned),
            for: mate,
            in: URL(fileURLWithPath: path, isDirectory: true)
        )
    }
}

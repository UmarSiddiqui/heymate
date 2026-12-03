//
//  CompanionManager+PersonProfile.swift
//  HeyMate
//
//  Keeps the person's profile current: rebuilt by the selected AI from saved
//  memory and recent asks when those change, at most twice a day.
//

import Foundation

extension CompanionManager {
    nonisolated static let personProfileTimeout: Duration = .seconds(60)

    var personProfileSources: PersonProfileSources {
        let memories = memoryItems
            .filter { $0.kind != .sessionSummary }
            .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
            .prefix(PersonProfileBuilder.maxMemories)
            .map { MateHeartbeatText.oneLine($0.text, limit: 240) }
            .filter { !$0.isEmpty }
        let active = mates.filter { !$0.archived }
        let names = Dictionary(active.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let asks = rememberConversationsEnabled ? MateHeartbeatContext.recentAsks(
            in: chatHistoryStore.loadAll(), mateID: mateDirectory.defaultMateID ?? UUID(),
            defaultMateID: mateDirectory.defaultMateID,
            excludingChats: Set(heartbeatStore.state.mates.values.map(\.sessionChatID)),
            automatedTexts: routines.map(\.task), allMates: names,
            window: 30 * 24 * 3600, now: Date(), limit: PersonProfileBuilder.maxAsks
        ) : []
        return PersonProfileSources(
            name: OnboardingTour.storedName,
            memories: Array(memories),
            recentAsks: asks,
            integrations: connectedIntegrationNames,
            mateJobs: active.map(\.job).filter { !$0.isEmpty }
        )
    }

    /// Rebuilds the profile in the background when it is due. `force` is the
    /// person's Rebuild button. Nothing happens without an AI to ask.
    func refreshPersonProfileIfNeeded(now: Date = Date(), force: Bool = false) {
        guard !HeyMateDataDirectory.isHostingTests, !isRebuildingPersonProfile else { return }
        let sources = personProfileSources
        let current = personProfile
        guard PersonProfileBuilder.isDue(current: current, sources: sources, now: now, force: force),
              let client = agentDraftingClient() else { return }
        isRebuildingPersonProfile = true
        let prompt = PersonProfileBuilder.userPrompt(current: current, sources: sources)
        Task { @MainActor [weak self] in
            let reply: String? = await withTaskGroup(of: String?.self) { group in
                group.addTask { @MainActor in
                    try? await client.analyzeImageStreaming(
                        images: [],
                        systemPrompt: PersonProfileBuilder.systemPrompt,
                        conversationHistory: [],
                        userPrompt: prompt,
                        onTextChunk: { _ in }
                    ).text
                }
                group.addTask {
                    try? await Task.sleep(for: Self.personProfileTimeout)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard let self else { return }
            self.isRebuildingPersonProfile = false
            guard let reply, var profile = PersonProfileBuilder.parse(reply), !profile.isEmpty else {
                HeyMateLog.log("👤 Profile rebuild returned nothing usable; kept the current one")
                return
            }
            profile.removed = current.removed
            profile.updatedAt = now
            profile.sourceSignature = sources.signature
            self.personProfile = profile
            PersonProfileStore.save(profile)
            HeyMateLog.log("👤 Profile rebuilt: \(profile.goals.count) goals, \(profile.projects.count) projects")
        }
    }

    /// The person removed one line in Settings › Memory.
    func updatePersonProfile(_ change: (inout PersonProfile) -> Void) {
        var profile = personProfile
        change(&profile)
        personProfile = profile
        guard !HeyMateDataDirectory.isHostingTests else { return }
        PersonProfileStore.save(profile)
    }

    func clearPersonProfile() {
        personProfile = .empty
        guard !HeyMateDataDirectory.isHostingTests else { return }
        PersonProfileStore.clear()
    }
}

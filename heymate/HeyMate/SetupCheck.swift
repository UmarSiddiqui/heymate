//
//  SetupCheck.swift
//  HeyMate
//
//  Settings › Permissions › Setup check: one list that says what is in the
//  way and fixes it in one press. Missing permissions open the exact System
//  Settings page, the AI sign-in shows which provider is signed in, and a
//  test asks the AI one tiny question to prove it actually answers.
//
//  The test is the only part that costs anything: one short turn on the
//  person's own AI plan, and only when they press Run check.
//

import SwiftUI

/// Main-actor bound because `HeyMatePermission`'s texts are.
enum SetupCheck {
    enum State: Equatable {
        case ok
        case missing
        case checking
    }

    enum Fix: Equatable {
        case openSettings(HeyMatePermission)
        case signIn
    }

    struct Row: Equatable, Identifiable {
        let id: String
        let title: String
        let detail: String
        let state: State
        var fix: Fix?
    }

    /// How the last "does the AI answer" test went.
    enum AITest: Equatable {
        case notRun
        case running
        case answered(milliseconds: Int)
        case failed(String)
    }

    /// The AI gets this long to answer the test before it counts as a failure.
    nonisolated static let aiTimeout: Duration = .seconds(30)
    static let aiTestSystemPrompt = "You are checking that HeyMate's AI connection works. Reply with the single word OK."
    static let aiTestPrompt = "Say OK."

    /// Every row, in the order the person should fix them: permissions,
    /// then the sign-in, then whether the AI answers.
    static func rows(
        granted: Set<HeyMatePermission>,
        required: [HeyMatePermission],
        signedInProviders: [String],
        currentProviderName: String,
        aiTest: AITest
    ) -> [Row] {
        var rows = required.map { permission in
            let on = granted.contains(permission)
            return Row(
                id: "permission.\(permission.rawValue)",
                title: permission.title,
                detail: on ? permission.onText : permission.offText,
                state: on ? .ok : .missing,
                fix: on ? nil : .openSettings(permission)
            )
        }
        let signedIn = !signedInProviders.isEmpty
        let activeName = currentProviderName.isEmpty ? signedInProviders.first : currentProviderName
        rows.append(Row(
            id: "ai.signIn",
            title: "AI sign-in",
            detail: signedIn
                ? "Signed in: \(signedInProviders.joined(separator: ", "))" + (activeName.map { ". HeyMate uses \($0)." } ?? ".")
                : "No AI is signed in, so HeyMate can't answer yet.",
            state: signedIn ? .ok : .missing,
            fix: signedIn ? nil : .signIn
        ))
        let answer: Row
        switch aiTest {
        case .notRun:
            answer = Row(id: "ai.answers", title: "AI answers", detail: "Not tested yet. Run check asks it one tiny question.", state: .checking)
        case .running:
            answer = Row(id: "ai.answers", title: "AI answers", detail: "Asking…", state: .checking)
        case .answered(let milliseconds):
            answer = Row(id: "ai.answers", title: "AI answers", detail: "Answered in \(formatted(milliseconds)).", state: .ok)
        case .failed(let reason):
            answer = Row(id: "ai.answers", title: "AI answers", detail: "No answer: \(reason)", state: .missing, fix: signedIn ? nil : .signIn)
        }
        rows.append(answer)
        return rows
    }

    /// "Everything's ready" or how many things need a look.
    static func summary(_ rows: [Row]) -> String {
        let missing = rows.filter { $0.state == .missing }.count
        if missing == 0 {
            return rows.contains { $0.state == .checking } ? "Nothing missing so far." : "Everything's ready."
        }
        return missing == 1 ? "1 thing needs a look." : "\(missing) things need a look."
    }

    static func formatted(_ milliseconds: Int) -> String {
        milliseconds < 1000 ? "\(milliseconds) ms" : String(format: "%.1f s", Double(milliseconds) / 1000)
    }

    /// One short turn through HeyMate's own agent, timed.
    static func testAI() async -> AITest {
        let started = Date()
        let client = MateAgentServeConversationClient(chatID: UUID())
        do {
            let reply = try await withThrowingTaskGroup(of: String?.self) { group in
                group.addTask { @MainActor in
                    try await client.analyzeImageStreaming(
                        images: [], systemPrompt: aiTestSystemPrompt, conversationHistory: [],
                        userPrompt: aiTestPrompt, onTextChunk: { _ in }
                    ).text
                }
                group.addTask {
                    try await Task.sleep(for: aiTimeout)
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard let reply else { return .failed("it didn't answer within 30 seconds.") }
            guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failed("the reply came back empty.")
            }
            return .answered(milliseconds: Int(Date().timeIntervalSince(started) * 1000))
        } catch is CancellationError {
            return .notRun
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

/// The section at the top of Settings › Permissions.
struct SetupCheckSection: View {
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var guide = PermissionGuide.shared
    @ObservedObject private var setup = MateAgentSetupController.shared
    @State private var aiTest: SetupCheck.AITest = .notRun
    @State private var isRunning = false

    private var rows: [SetupCheck.Row] {
        SetupCheck.rows(
            granted: guide.granted,
            required: HeyMatePermission.core,
            signedInProviders: setup.providers.filter(\.authenticated).map(\.name),
            currentProviderName: setup.currentProviderName,
            aiTest: aiTest
        )
    }

    var body: some View {
        SettingsSection(
            "Setup check",
            footer: SetupCheck.summary(rows),
            headerAccessory: AnyView(
                Button(isRunning ? "Checking…" : "Run check") { run() }
                    .dsCapsuleButtonStyle(.secondary)
                    .disabled(isRunning)
            )
        ) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { SettingsDivider() }
                SettingsRow(row.title, subtitle: row.detail, systemImage: symbol(for: row.state)) {
                    if let fix = row.fix {
                        Button(fixTitle(fix)) { apply(fix) }
                            .dsCapsuleButtonStyle(.primary)
                    }
                }
            }
        }
    }

    private func symbol(for state: SetupCheck.State) -> String {
        switch state {
        case .ok: return "checkmark.circle"
        case .missing: return "exclamationmark.circle"
        case .checking: return "circle.dashed"
        }
    }

    private func fixTitle(_ fix: SetupCheck.Fix) -> String {
        switch fix {
        case .openSettings: return "Open Settings"
        case .signIn: return "Sign in…"
        }
    }

    private func apply(_ fix: SetupCheck.Fix) {
        switch fix {
        case .openSettings(let permission):
            PermissionGuide.markAsked(permission)
            PermissionGuide.openSettings(permission)
        case .signIn:
            navigation.reveal(.yourAI)
        }
    }

    private func run() {
        isRunning = true
        aiTest = .running
        Task {
            await guide.refresh()
            await setup.check(MateAgentEngineConfiguration.load())
            aiTest = setup.providers.contains(where: \.authenticated)
                ? await SetupCheck.testAI()
                : .failed("sign in to an AI first.")
            isRunning = false
        }
    }
}

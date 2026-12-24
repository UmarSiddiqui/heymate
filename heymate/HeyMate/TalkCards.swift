//
//  TalkCards.swift
//  HeyMate
//
//  The cards work sits on: yellow when only the person can settle it, paper
//  or mint while HeyMate is on it. The open notch and the day window show
//  the same ones, so an approval says and does the same thing in both.
//

import SwiftUI

struct TalkCardSurface: ViewModifier {
    /// Nil is cream paper with its dot grid.
    var color: Color?

    func body(content: Content) -> some View {
        content
            .environment(\.dsInk, .paper)
            .environment(\.colorScheme, .light)
            .foregroundStyle(DS.Colors.paperInk)
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if let color { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(color) }
                else { PaperSurface(cornerRadius: 18) }
            }
    }
}

/// The small line and the big line on top of a card, where nothing around
/// the card already says them.
private struct TalkCardTitle: View {
    var small: String?
    let big: String
    var ink: Color = DS.Colors.needsYouInk

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let small { Text(small).font(.system(size: 14, weight: .semibold)).foregroundStyle(ink) }
            Text(big).font(.system(size: 21, weight: .bold, design: .rounded)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension NotchAsk {
    /// How the ask is put to the person.
    @MainActor
    func words(_ manager: CompanionManager) -> NotchWords {
        switch self {
        case .run(let run):
            return NotchWords(small: title, big: run.status == .awaitingPlanApproval ? "go ahead with this?" : "can I do this?")
        case .inbox(let item):
            let mate = manager.mates.first { $0.id == item.mateID }
            let isOther = item.mateID != manager.mateDirectory.defaultMateID
            return NotchWords(small: isOther ? "\(mate?.name ?? item.mateName) needs you" : "I need you for this", big: title)
        }
    }
}

// MARK: - Needs you

struct TalkAskCard: View {
    @ObservedObject var companionManager: CompanionManager
    let ask: NotchAsk
    var small: String?
    var title: String?
    /// The tallest a plan or its details may get before they scroll.
    var room: CGFloat = 200
    let onAnswer: (String) -> Void
    let onOpenChat: (AgentChatOwner?) -> Void
    var changeLabel = "change it in chat"
    /// Set where the composer has to be pointed at this question first. In
    /// the notch the open question already owns it.
    var onAnswerInWords: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title { TalkCardTitle(small: small, big: title) }
            switch ask {
            case .run(let run): runBody(run)
            case .inbox(let item): inboxBody(item)
            }
        }
        .modifier(TalkCardSurface(color: DS.Colors.needsYou))
    }

    @ViewBuilder
    private func runBody(_ run: AgentRun) -> some View {
        if run.status == .awaitingPlanApproval {
            if !run.error.isEmpty { Text(run.error).font(.system(size: 14, weight: .semibold)) }
            NotchFittedScroll(limit: room) {
                ChatMarkdownText(text: run.planText.isEmpty ? run.prompt : run.planText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            buttons {
                Button("go ahead") { companionManager.approveAgentPlan(runID: run.id) }
                    .buttonStyle(NotchTalkButtonStyle(kind: .ink))
                Button("drop it") { companionManager.dismissAgentPlan(runID: run.id) }
                    .buttonStyle(NotchTalkButtonStyle(kind: .outline))
                Button(changeLabel) { onOpenChat(run.chatOwner) }
                    .buttonStyle(NotchTalkButtonStyle(kind: .plain))
            }
        } else {
            Text(run.latestAction).font(.system(size: 17)).fixedSize(horizontal: false, vertical: true)
            if let details = run.pendingApprovalDetails, !details.isEmpty {
                NotchFittedScroll(limit: room) {
                    Text(details).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel("Approval request details")
            }
            buttons {
                Button("allow it") { companionManager.resolvePresentedApproval(run: run, approve: true) }
                    .buttonStyle(NotchTalkButtonStyle(kind: .ink))
                Button("no") { companionManager.resolvePresentedApproval(run: run, approve: false) }
                    .buttonStyle(NotchTalkButtonStyle(kind: .outline))
            }
        }
    }

    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        WrappingRowLayout(spacing: 10) { content() }
    }

    @ViewBuilder
    private func inboxBody(_ item: MateInboxItem) -> some View {
        switch item.kind {
        case .question(_, let suggested, let choices):
            let options = choices.isEmpty ? [suggested].compactMap { $0 } : choices
            if !options.isEmpty {
                buttons {
                    ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        Button(option) { onAnswer(option) }
                            .buttonStyle(NotchTalkButtonStyle(kind: index == 0 ? .ink : .outline))
                    }
                }
            }
            inWords(options.isEmpty ? "say or type your answer." : "or say it, or type it.")
        case .signIn(let site, let address, let reason, _):
            Text(reason.isEmpty ? "I can't carry on until you're signed in to \(site)." : reason)
                .font(.system(size: 16)).fixedSize(horizontal: false, vertical: true)
            buttons {
                if let address, let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()) {
                    Button("open \(url.host() ?? site)") { NSWorkspace.shared.open(url) }.buttonStyle(NotchTalkButtonStyle(kind: .ink))
                }
                Button("I'm signed in") { onAnswer("done") }.buttonStyle(NotchTalkButtonStyle(kind: .outline))
            }
        case .routineFailed:
            inWords("tell me what to do differently.")
        case .appliedChange, .proposal:
            EmptyView()
        }
    }

    @ViewBuilder
    private func inWords(_ hint: String) -> some View {
        if let onAnswerInWords {
            Button("answer in your own words", action: onAnswerInWords)
                .buttonStyle(NotchTalkButtonStyle(kind: .plain))
        } else {
            Text(hint).font(.system(size: 15)).foregroundStyle(DS.Colors.needsYouInk)
        }
    }
}

/// A connected app waiting on a yes. Same facts and choices as
/// `ConnectorToolApprovalCard`, on yellow.
struct TalkCallCard: View {
    let companionManager: CompanionManager
    @ObservedObject var connectors: ConnectorToolCoordinator
    let request: ConnectorToolApprovalRequest
    var titled = false
    var room: CGFloat = 200
    @State private var showsDetails = false

    init(companionManager: CompanionManager, request: ConnectorToolApprovalRequest, titled: Bool = false, room: CGFloat = 200) {
        self.companionManager = companionManager
        connectors = companionManager.connectorToolCoordinator
        self.request = request
        self.titled = titled
        self.room = room
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if titled { TalkCardTitle(small: "needs your ok", big: ConnectorToolCallDescription.spokenQuestion(for: request)) }
            if request.actions.count > 1 {
                NotchFittedScroll(limit: room) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(request.actions.enumerated()), id: \.offset) { _, action in
                            Text(action).font(.system(size: 16)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            DisclosureGroup(isExpanded: $showsDetails.withDisclosureSound()) {
                NotchFittedScroll(limit: min(room, 140)) {
                    Text("\(request.toolName)\n\n\(request.argumentsSummary)")
                        .font(DS.Fonts.mono).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, 6)
                if let owner = request.owner {
                    Button("what I'm allowed to do") { companionManager.openMateSettings(mateID: owner.mateID, section: .permissions) }
                        .buttonStyle(NotchTalkButtonStyle(kind: .plain))
                }
            } label: {
                HStack(spacing: 6) {
                    Text("exactly what I'll send").font(.system(size: 14, weight: .semibold))
                    Text(request.risk.displayName).font(.system(size: 13)).foregroundStyle(DS.Colors.needsYouInk)
                    Spacer(minLength: 0)
                    if let expiresAt = connectors.pendingExpiresAt {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let left = max(0, Int(expiresAt.timeIntervalSince(context.date).rounded(.up)))
                            Text(String(format: "%d:%02d", left / 60, left % 60))
                                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(DS.Colors.needsYouInk)
                                .accessibilityLabel("\(left) seconds left to answer")
                        }
                    }
                }
            }
            .disclosureGroupStyle(.ds)
            WrappingRowLayout(spacing: 10) {
                Button("yes, do it") { connectors.approvePendingRequest() }
                    .buttonStyle(NotchTalkButtonStyle(kind: .ink))
                Button("not now") { connectors.denyPendingRequest() }
                    .buttonStyle(NotchTalkButtonStyle(kind: .outline))
                if let summary = MateApprovalRuleGate.offeredSummary(for: request.id) {
                    Button("always allow this") {
                        MateApprovalRuleGate.approveAlways(request.id)
                        connectors.approvePendingRequest()
                    }
                    .buttonStyle(NotchTalkButtonStyle(kind: .plain))
                    .help(summary)
                }
            }
        }
        .modifier(TalkCardSurface(color: DS.Colors.needsYou))
        .id(request.id)
    }
}

/// Questions about what was just asked for. Nothing happens until one is
/// answered with a click, and the safe answer is the filled button.
struct TalkConfirmation: View {
    @ObservedObject var companionManager: CompanionManager

    var body: some View {
        if companionManager.pendingDestructiveConfirmation != nil {
            card("this would delete, overwrite, send, or spend. I'll only start if you say so.", yes: "do it", no: "don't",
                 onYes: companionManager.confirmPendingDestructiveWork, onNo: companionManager.cancelPendingDestructiveWork)
        } else if let training = companionManager.openCodeTrainingNotice {
            card(training.detail, yes: "send anyway", no: "don't send",
                 onYes: companionManager.confirmOpenCodeTrainingSend, onNo: { companionManager.cancelOpenCodeTrainingSend() })
        } else if companionManager.pendingMemoryClearConfirmation {
            card("delete everything I remember? this can't be undone.", yes: "delete it", no: "keep it",
                 onYes: companionManager.confirmPendingMemoryClear, onNo: companionManager.cancelPendingMemoryClear)
        }
    }

    private func card(_ text: String, yes: String, no: String, onYes: @escaping () -> Void, onNo: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(text).font(.system(size: 16)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(no, action: onNo).buttonStyle(NotchTalkButtonStyle(kind: .ink))
                Button(yes, action: onYes).buttonStyle(NotchTalkButtonStyle(kind: .outline))
            }
        }
        .modifier(TalkCardSurface(color: DS.Colors.needsYou))
    }
}

// MARK: - At work

struct TalkJobCard: View {
    let companionManager: CompanionManager
    let run: AgentRun
    var titled = false
    /// Nil is paper.
    var color: Color?
    /// Shows a finished file in place. Without it the file opens in its app.
    var onPreview: ((URL) -> Void)?
    /// A line to show when a file won't open; nil clears it.
    let onNotice: (String?) -> Void
    @AppStorage(NotchUsageStore.reduceMotionKey) private var reducesNotchMotion = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let files = run.status.isTerminal ? AgentWorkResults.artifactURLs(in: run) : []
        VStack(alignment: .leading, spacing: 14) {
            if titled { TalkCardTitle(small: run.statusLine, big: NotchWords.oneLine(run.title, limit: 90), ink: DS.Colors.atWorkInk) }
            if run.status.isTerminal {
                if run.status == .failed, titled, !run.error.isEmpty {
                    Text(NotchWords.oneLine(run.error, limit: 220)).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(files.prefix(3), id: \.self) { file in
                    Button { open(file) } label: {
                        Label(file.lastPathComponent, systemImage: "doc.text")
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(NotchPressStyle())
                    .pointerCursor()
                    .help("Open \(file.lastPathComponent)")
                }
                WrappingRowLayout(spacing: 10) {
                    if let file = files.first {
                        Button("open it") { open(file) }.buttonStyle(NotchTalkButtonStyle(kind: .ink))
                    }
                    Button("show the folder") { companionManager.revealAgentFolder(runID: run.id) }
                        .buttonStyle(NotchTalkButtonStyle(kind: .outline))
                }
            } else {
                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(NotchJobStep.list(for: run)) { stepRow($0) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button("stop") { companionManager.cancelAgent(runID: run.id) }
                        .buttonStyle(NotchTalkButtonStyle(kind: .outline))
                }
            }
        }
        .modifier(TalkCardSurface(color: color))
    }

    private func open(_ file: URL) {
        if let onPreview, AgentWorkResults.verifiedFile(file) { onPreview(file) }
        else { onNotice(AgentWorkResults.openFile(file, from: run)) }
    }

    private func stepRow(_ step: NotchJobStep) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Group {
                if step.isDone { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)) }
                else { NotchSpinner(isStill: reducesMotion || reducesNotchMotion) }
            }
            .frame(width: 18, height: 20)
            .accessibilityLabel(step.isDone ? "Done" : "Working on it")
            Text(step.text)
                .font(.system(size: 16, weight: step.isDone ? .regular : .bold))
                .foregroundStyle(step.isDone ? DS.Colors.paperInk.opacity(0.7) : DS.Colors.paperInk)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }
}

extension AgentWorkResults {
    /// Opens a job's file, or points at it in Finder when opening it would
    /// run it. Returns what to tell the person when neither worked.
    @MainActor
    static func openFile(_ file: URL, from run: AgentRun) -> String? {
        let runs = FileManager.default.isExecutableFile(atPath: file.path)
            || ["app", "command", "tool", "sh", "scpt", "workflow", "pkg", "dmg", "terminal"].contains(file.pathExtension.lowercased())
        let result = presentArtifact(in: [run], runID: nil, path: file.path, reveal: runs,
                                     open: { NSWorkspace.shared.open($0) },
                                     revealFile: { NSWorkspace.shared.activateFileViewerSelecting([$0]) })
        return result.isError ? "I couldn't open that file. it may have moved." : nil
    }
}

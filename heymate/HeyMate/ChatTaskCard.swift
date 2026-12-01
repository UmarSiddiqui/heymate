import AppKit
import SwiftUI

/// Presentation derives from persisted jobs; it never infers ownership from text.
nonisolated enum ChatTaskPresentation {
    static func belongs(_ run: AgentRun, to chat: ChatSession, defaultMateID: UUID) -> Bool {
        let owners = [run.chatOwner, run.chatOwner?.requester].compactMap { $0 }
        return owners.contains { $0.chatID == chat.id && $0.mateID == (chat.mateID ?? defaultMateID) }
    }

    static func noticeTitle(_ status: AgentRunStatus) -> String {
        switch status {
        case .succeeded: return "Result ready"
        case .failed: return "Task failed"
        case .cancelled: return "Task stopped"
        case .awaitingPlanApproval: return "Plan needs approval"
        case .waitingForApproval: return "Permission needed"
        default: return "Task in progress"
        }
    }

    static func icon(_ status: AgentRunStatus) -> String {
        switch status {
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .cancelled: return "stop.circle"
        case .awaitingPlanApproval, .waitingForApproval: return "hand.raised.fill"
        default: return "ellipsis.circle"
        }
    }

    static func progress(_ run: AgentRun) -> [AgentActivityEntry] {
        run.activity.filter { $0.kind == .progress || $0.kind == .status }
    }

    static func elapsed(_ run: AgentRun) -> String? {
        guard let end = run.finishedAt, let start = run.startedAt, end >= start else { return nil }
        let seconds = Int(end.timeIntervalSince(start))
        if seconds >= 3600 { return "\(seconds / 3600)h \((seconds % 3600) / 60)m" }
        if seconds >= 60 { return "\(seconds / 60)m \(seconds % 60)s" }
        return "\(seconds)s"
    }

    static func artifactURL(_ path: String, workspace: URL) -> URL? {
        let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("[local path]"), !value.contains("[REDACTED]") else { return nil }
        if let url = URL(string: value), let scheme = url.scheme {
            return ["https", "http"].contains(scheme.lowercased()) && url.host != nil ? url : nil
        }
        return URL(fileURLWithPath: value, relativeTo: workspace).standardizedFileURL
    }
}

struct TaskProgressDisclosure: View {
    let run: AgentRun
    @Environment(\.dsInk) private var ink
    @State private var expanded = false
    @State private var revealedCount = 40

    var body: some View {
        let entries = ChatTaskPresentation.progress(run)
        if !entries.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 10) {
                        if entries.count > revealedCount {
                            Button("Earlier updates (\(entries.count - revealedCount))") { revealedCount += 40 }
                                .buttonStyle(.plain).font(DS.Fonts.caption)
                        }
                        ForEach(entries.suffix(revealedCount)) { entry in
                            HStack(alignment: .top, spacing: 10) {
                                Text(entry.createdAt.formatted(date: .omitted, time: .shortened))
                                    .font(DS.Fonts.micro).monospacedDigit()
                                    .foregroundStyle(ink.tertiary)
                                    .frame(width: 54, alignment: .leading)
                                Text(AgentReceiptPrivacy.privateAnswer(entry.text))
                                    .font(DS.Fonts.caption).foregroundStyle(ink.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }
                .frame(height: min(240, CGFloat(min(entries.count, revealedCount)) * 48 + 12))
            } label: {
                Text("\(entries.count) progress \(entries.count == 1 ? "update" : "updates")")
                    .font(DS.Fonts.caption).foregroundStyle(ink.secondary)
            }
            .disclosureGroupStyle(.ds)
            .accessibilityLabel("Progress for \(run.title), \(entries.count) updates")
        }
    }
}

struct ChatTaskCard: View {
    let run: AgentRun
    let mateName: String
    @ObservedObject var manager: CompanionManager
    var initiallyExpanded = false
    var artifactPaths: [String] = []
    @State private var expanded = false
    @State private var showsFollowUp = false
    @State private var followUp = ""
    @State private var feedback: String?

    private var current: AgentRun { manager.agentRuns.first { $0.id == run.id } ?? run }
    private var tint: Color { current.status == .failed || current.status.needsUser ? DS.Colors.warningText : DS.Colors.accent }
    private var answer: String { AgentReplyBlocks.extract(from: FloatingAgentReportContent.answer(for: current)).spokenText }
    private var artifacts: [URL] {
        let blocks = AgentReplyBlocks.extract(from: current.privateFinalResult ?? current.summary)
        var seen = Set<URL>()
        return (artifactPaths + (current.privateArtifactPaths ?? []) + blocks.presentedArtifacts).compactMap {
            ChatTaskPresentation.artifactURL($0, workspace: current.workspaceURL)
        }.filter { seen.insert($0).inserted }
    }

    /// Work sits on paper. A permission ask stays dark with an amber edge.
    private var onPaper: Bool { current.status != .waitingForApproval }

    private var statusDot: Color {
        switch current.status {
        case .succeeded: DS.Colors.success
        case .failed: DS.Colors.destructive
        case .cancelled: DS.Colors.paperInkSecondary
        case .awaitingPlanApproval, .waitingForApproval: DS.Colors.warningText
        default: DS.Colors.accent
        }
    }

    private var stripDetail: String {
        var parts = [mateName]
        if let elapsed = ChatTaskPresentation.elapsed(current) { parts.append(elapsed) }
        return "· " + parts.joined(separator: " · ")
    }

    /// A slight, stable lean so a run of cards reads as sheets on a desk.
    private var tilt: Double {
        guard !expanded, !showsFollowUp else { return 0 }
        return Double(run.id.uuid.0 % 7) / 10 - 0.3
    }

    var body: some View {
        Group {
            if onPaper {
                VStack(alignment: .leading, spacing: 0) {
                    PaperStrip(dot: statusDot, status: FloatingAgentPresentation.statusLabel(current.status),
                               detail: stripDetail) {
                        if let date = current.finishedAt {
                            Text(date.formatted(date: .abbreviated, time: .shortened))
                                .font(DS.Fonts.micro).foregroundStyle(DS.Colors.paperInkSecondary)
                        }
                    }
                    content.padding(16)
                }
                .paperCard(cornerRadius: 16, tilt: tilt)
            } else {
                content
                    .padding(16)
                    .foregroundStyle(DS.Colors.textPrimary)
                    .background { PermissionSurface(cornerRadius: 18) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { CueShimmer(subject: run.id.uuidString).clipShape(RoundedRectangle(cornerRadius: 18)) }
        .cueGlow(.permissionAsk, subject: run.id.uuidString, cornerRadius: 18)
        .cueMotion(.jobStarted, .jobDone, .surprised, subject: run.id.uuidString)
        .onAppear { if initiallyExpanded { expanded = true } }
        .onChange(of: current.resultDeliveryKey) { _, _ in showsFollowUp = false; feedback = nil }
    }

    private var ink: DSInk { onPaper ? .paper : .dark }

    @ViewBuilder
    private var content: some View {
        let presentedApproval = current
        VStack(alignment: .leading, spacing: 12) {
            if onPaper {
                Text(current.title)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(ink.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: ChatTaskPresentation.icon(current.status)).foregroundStyle(tint)
                        .font(.system(size: 18))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(current.title).font(DS.Fonts.reading.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            Text(mateName)
                            Text("·")
                            Text(FloatingAgentPresentation.statusLabel(current.status))
                        }.font(DS.Fonts.caption).foregroundStyle(DS.Colors.textTertiary)
                    }
                }
            }
            if current.status == .waitingForApproval {
                AgentApprovalDetails(run: current)
                HStack(spacing: 8) {
                    Button("Allow once") { manager.resolvePresentedApproval(run: presentedApproval, approve: true) }
                        .dsCapsuleButtonStyle(.secondary)
                    Button("Deny") { manager.resolvePresentedApproval(run: presentedApproval, approve: false) }
                        .dsCapsuleButtonStyle(.quiet)
                }
            }
            if current.status.isTerminal {
                if expanded {
                    ChatMarkdownText(text: answer)
                } else {
                    Text(answer).font(DS.Fonts.reading).lineSpacing(3).lineLimit(3)
                        .foregroundStyle(ink.secondary)
                }
                // Keep the exact deliverable address visible even when the
                // answer is collapsed; the private chat owns these references.
                let files = Array(artifacts.filter(\.isFileURL).prefix(4))
                if !files.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(files, id: \.absoluteString) { url in
                            Text(AgentWorkResults.verifiedFile(url) ? url.path : url.path + " (missing or unreadable)")
                                .font(DS.Fonts.code).foregroundStyle(ink.secondary)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ink.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                HStack(spacing: 6) {
                    Button(expanded ? "Hide result" : "Open result") { expanded.toggle() }
                        .dsCapsuleButtonStyle(expanded ? .secondary : .primary)
                    Button("Follow up") { showsFollowUp.toggle() }
                        .dsCapsuleButtonStyle(.secondary)
                        .disabled(!manager.canSendAgentFollowUp(runID: current.id))
                    if current.status == .failed {
                        Button("Retry") {
                            feedback = manager.retryTask(runID: current.id)
                                ? "Retry accepted for planning. Writes still require approval."
                                : manager.agentRevealErrorText
                        }
                        .dsCapsuleButtonStyle(.secondary)
                        .disabled(!manager.canSendAgentFollowUp(runID: current.id))
                    }
                    Button("Show in Finder") { manager.revealAgentFolder(runID: current.id) }
                        .dsCapsuleButtonStyle(.quiet)
                        .accessibilityLabel("Show task files in Finder")
                }
                if showsFollowUp {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Continue this task…", text: $followUp, axis: .vertical)
                            .lineLimit(1...4).textFieldStyle(.plain).font(DS.Fonts.reading)
                            .foregroundStyle(ink.primary)
                            .padding(10)
                            .background(ink.isPaper ? Color.white : DS.Colors.surface1,
                                        in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ink.rule))
                            .accessibilityLabel("Follow up on \(current.title)")
                        Button("Send follow-up", action: sendFollowUp)
                            .disabled(followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .dsCapsuleButtonStyle(.primary, height: DS.ControlSize.small)
                    }
                }
                if expanded {
                    ForEach(artifacts, id: \.absoluteString) { url in
                        Button {
                            if url.isFileURL && !FileManager.default.fileExists(atPath: url.path) {
                                feedback = "Artifact is no longer available."
                            } else if !NSWorkspace.shared.open(url) { feedback = "Couldn't open this artifact." }
                        } label: {
                            Label(url.isFileURL ? url.lastPathComponent : (url.host ?? "Open link"),
                                  systemImage: url.isFileURL ? "doc" : "link")
                                .font(DS.Fonts.caption).lineLimit(1)
                                .foregroundStyle(DS.Colors.accent)
                        }.buttonStyle(.plain).help(url.isFileURL ? url.path : url.absoluteString)
                    }
                    if let changes = current.workspaceChangeSummary {
                        Text("Files: \(changes.addedCount) added · \(changes.modifiedCount) modified · \(changes.deletedCount) deleted")
                            .font(DS.Fonts.caption).foregroundStyle(ink.secondary)
                        ForEach(changes.displayedChanges, id: \.path) { change in
                            Text("\(change.kind.rawValue): \(change.path)")
                                .font(DS.Fonts.code).foregroundStyle(ink.secondary)
                                .textSelection(.enabled)
                        }
                        if changes.omittedDisplayPathCount > 0 {
                            Text("\(changes.omittedDisplayPathCount) more changed files")
                                .font(DS.Fonts.caption).foregroundStyle(ink.tertiary)
                        }
                    }
                }
            } else {
                Text(AgentReceiptPrivacy.privateAnswer(current.latestAction))
                    .font(DS.Fonts.caption).foregroundStyle(ink.secondary).lineLimit(2)
            }
            TaskProgressDisclosure(run: current)
            if let feedback {
                Text(feedback).font(DS.Fonts.caption).foregroundStyle(ink.secondary)
                    .textSelection(.enabled).accessibilityLabel(feedback)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.dsInk, ink)
    }

    private func sendFollowUp() {
        let instruction = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return }
        if manager.sendAgentFollowUp(runID: current.id, instruction: instruction) {
            followUp = ""; showsFollowUp = false
            feedback = "Follow-up accepted for processing."
        } else { feedback = manager.agentRevealErrorText }
    }
}

struct TaskUpdatesPopover: View {
    @ObservedObject var manager: CompanionManager
    @ObservedObject var inbox: MateInboxStore
    @ObservedObject var connectorApprovals: ConnectorToolCoordinator
    var focusedAttention: MateDigestItem? = nil
    let onOpened: () -> Void
    let onEscape: () -> Void
    @State private var error: String?
    @State private var proposalReceipt: String?
    @State private var tab = Tab.attention
    @State private var activityMateID: UUID?

    private enum Tab: String, CaseIterable {
        case attention = "Needs you"
        case activity = "Activity"
    }

    private var approvals: [AgentRun] {
        manager.agentRuns.filter { run in
            guard run.status.needsUser else { return false }
            if let targetID = focusedAttention?.targetID { return run.id == targetID }
            return run.chatOwner.map { isAttentionMate($0.mateID) } == true
        }.sorted { $0.createdAt > $1.createdAt }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let focusedMateID = focusedAttention?.mateID, let mate = manager.mates.first(where: { $0.id == focusedMateID }) {
                Text("\(mate.name) needs you").font(DS.Fonts.title)
            } else {
                HStack {
                    Text(tab == .attention ? "Waiting on You" : "Activity").font(DS.Fonts.title)
                    Spacer()
                    Button(tab == .attention ? "Activity" : "Back to questions") {
                        tab = tab == .attention ? .activity : .attention
                    }
                    .buttonStyle(.plain)
                    .font(DS.Fonts.caption)
                    .foregroundStyle(DS.Colors.textSecondary)
                }
            }
            if let proposalReceipt {
                Label(proposalReceipt, systemImage: "checkmark.circle")
                    .font(DS.Fonts.caption.weight(.semibold))
                    .foregroundStyle(DS.Colors.success)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if tab == .attention { attention }
                    else { activity }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 410)
            if let error { Text(error).font(DS.Fonts.caption).foregroundStyle(DS.Colors.warningText) }
        }.padding(18).frame(width: 360).foregroundStyle(DS.Colors.textPrimary)
            .onExitCommand(perform: onEscape)
    }

    @ViewBuilder private var attention: some View {
        let targetID = focusedAttention?.targetID
        let pending = if let targetID {
            (inbox.pendingItems + inbox.queuedProposals).filter { $0.id == targetID && isAttentionMate($0.mateID) }
        } else {
            inbox.blockingItems.filter { isAttentionMate($0.mateID) }
        }
        let request = connectorApprovals.pendingRequest.flatMap { request in
            targetID == nil && request.owner.map { isAttentionMate($0.mateID) } == true ? request : nil
        }
        if let request, let owner = request.owner {
            VStack(alignment: .leading, spacing: 8) {
                Text(request.connectorDisplayName).font(DS.Fonts.caption)
                Text(request.actions.isEmpty ? "Permission needed" : request.actions.joined(separator: "\n"))
                    .font(DS.Fonts.body)
                DisclosureGroup("Request details") {
                    Text(AgentReceiptPrivacy.privateToolDetails(request.argumentsSummary))
                        .font(DS.Fonts.caption).textSelection(.enabled)
                }.font(DS.Fonts.caption)
                HStack {
                    Button("Deny") { connectorApprovals.resolvePendingRequest(id: request.id, approve: false) }
                    Button("Allow once") { connectorApprovals.resolvePendingRequest(id: request.id, approve: true) }
                    if MateApprovalRuleGate.offeredSummary(for: request.id) != nil {
                        Button("Always allow this") {
                            MateApprovalRuleGate.approveAlways(request.id)
                            connectorApprovals.resolvePendingRequest(id: request.id, approve: true)
                        }
                        .help(MateApprovalRuleGate.offeredSummary(for: request.id) ?? "")
                    }
                    Spacer()
                    Button("Open chat") { open(mateID: owner.mateID, chatID: owner.chatID) }
                }.font(DS.Fonts.caption)
            }.padding(12).background { PermissionSurface(cornerRadius: 14) }
        }
        ForEach(Array(pending.enumerated()), id: \.element.id) { index, item in
            if let proposal = item.proposal {
                MateProposalRow(item: item, proposal: proposal, tilt: index.isMultiple(of: 2) ? -0.6 : 0.5, act: { action in
                    guard let result = manager.decideMateProposal(id: item.id, action: action) else { return false }
                    if result == .adjusted { onOpened() }
                    else { proposalReceipt = result.receipt }
                    return true
                }, confirmSchedule: { review in
                    guard let result = manager.confirmRecurringMateProposal(review) else { return false }
                    proposalReceipt = result.receipt
                    return true
                })
            } else {
                MateInboxQuestionRow(item: item,
                    answer: { manager.answerMateInboxItem(id: item.id, answer: $0) },
                    open: { open(mateID: item.mateID, chatID: item.chatID) },
                    dismiss: {
                        _ = inbox.resolve(id: item.id, summary: "Dismissed")
                    })
            }
        }
        ForEach(approvals) { run in updateRow(run, notice: nil) }
        if pending.isEmpty && request == nil && approvals.isEmpty {
            Text("You're caught up. Check Activity for what Mates did.")
                .font(DS.Fonts.body).foregroundStyle(DS.Colors.textSecondary)
        }
    }

    @ViewBuilder private var activity: some View {
        let work = MateInboxTaskActivity.group(inbox.work.filter { isCurrentMate($0.mateID) })
        let mateIDs = Set(work.map { $0.current.mateID })
        let visibleWork = work.filter { activityMateID == nil || $0.current.mateID == activityMateID }
        let running = visibleWork.filter { $0.current.state == .running }
        let recent = visibleWork.filter { $0.current.state != .running }
        if mateIDs.count > 1 {
            Picker("Mate", selection: $activityMateID) {
                Text("All Mates").tag(nil as UUID?)
                ForEach(manager.mates.filter { mateIDs.contains($0.id) }) { mate in
                    Text(mate.name).tag(Optional(mate.id))
                }
            }.font(DS.Fonts.caption)
        }
        if !running.isEmpty {
            Text("Working now").font(DS.Fonts.caption.weight(.semibold))
            ForEach(running, content: workRow)
        }
        if !recent.isEmpty {
            Text("Recent work").font(DS.Fonts.caption.weight(.semibold))
            ForEach(recent.prefix(30), content: workRow)
        }
        ForEach(manager.taskNotices) { notice in
            if let run = manager.agentRuns.first(where: { notice.matches($0) }),
               activityMateID == nil || activityMateID == run.chatOwner?.mateID {
                updateRow(run, notice: notice)
            }
        }
        if visibleWork.isEmpty && manager.taskNotices.isEmpty {
            Text("Mate tasks and results appear here as they work.")
                .font(DS.Fonts.body).foregroundStyle(DS.Colors.textSecondary)
        }
    }

    private func workRow(_ task: MateInboxTaskActivity) -> some View {
        let entry = task.current
        return MateInboxWorkRow(work: entry,
            open: { open(mateID: entry.mateID, chatID: entry.chatID, resultKey: entry.resultKey) },
            perform: { manager.actOnMateInboxWork(id: entry.id, action: $0, message: $1) },
            pendingItem: inbox.pendingItems.first { $0.workID == entry.id },
            answer: { manager.answerMateInboxItem(id: $0, answer: $1) },
            earlierAttempts: task.earlier,
            openAttempt: { attempt in
                open(mateID: attempt.mateID, chatID: attempt.chatID, resultKey: attempt.resultKey)
            })
    }

    private func isAttentionMate(_ id: UUID) -> Bool {
        (focusedAttention == nil || focusedAttention?.mateID == id) && isCurrentMate(id)
    }

    private func isCurrentMate(_ id: UUID) -> Bool {
        manager.mates.contains { $0.id == id && !$0.archived }
    }

    private func open(mateID: UUID, chatID: UUID, resultKey: String? = nil) {
        if manager.openMateInboxChat(mateID: mateID, chatID: chatID, resultKey: resultKey) { onOpened() }
        else { error = "Original chat is unavailable." }
    }

    private func updateRow(_ run: AgentRun, notice: FloatingAgentNotice?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if manager.openTaskChat(runID: run.id) { onOpened() }
                else { error = "Original chat is unavailable. Task history has been kept." }
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: ChatTaskPresentation.icon(run.status))
                        .foregroundStyle(run.status.needsUser || run.status == .failed ? DS.Colors.warningText : DS.Colors.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ChatTaskPresentation.noticeTitle(run.status)).font(DS.Fonts.caption.weight(.semibold))
                        Text(run.title).font(DS.Fonts.body).lineLimit(2)
                        if let mate = manager.mates.first(where: { $0.id == run.chatOwner?.mateID }) {
                            Text(mate.name).font(DS.Fonts.micro).foregroundStyle(DS.Colors.textTertiary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Open original task chat")
            if let notice {
                Button { manager.dismissTaskNotice(id: notice.id) } label: {
                    Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Dismiss update for \(run.title)")
            }
        }.padding(10).background(DS.Colors.surface2, in: RoundedRectangle(cornerRadius: 12))
    }
}

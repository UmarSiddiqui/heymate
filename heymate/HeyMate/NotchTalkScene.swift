//
//  NotchTalkScene.swift
//  HeyMate
//
//  What the open notch says, worked out from plain values so it can be
//  tested without a window: the small line, the big line, a job's steps and
//  what is waiting on the person.
//

import Foundation

/// What the person last said to HeyMate and what came back.
nonisolated struct NotchExchange: Equatable {
    let question: ChatMessage?
    let answer: ChatMessage?

    /// How long the notch keeps showing the last exchange when reopened.
    /// Later than this it greets instead; the chat still has everything.
    static let freshness: TimeInterval = 10 * 60

    static func latest(in messages: [ChatMessage], now: Date) -> Self? {
        guard let last = messages.last, now.timeIntervalSince(last.createdAt) < freshness else { return nil }
        guard let index = messages.lastIndex(where: { $0.role == .user }) else {
            return Self(question: nil, answer: last)
        }
        return Self(question: messages[index], answer: messages[(index + 1)...].last { $0.role == .assistant })
    }

    /// A job HeyMate started while answering this, or the one that reported back.
    func run(in runs: [AgentRun], chatID: UUID) -> AgentRun? {
        if let id = answer?.taskRunID, let run = runs.first(where: { $0.id == id }) { return run }
        guard let question else { return nil }
        return runs.filter { $0.chatOwner?.chatID == chatID && $0.createdAt >= question.createdAt }
            .max { $0.createdAt < $1.createdAt }
    }
}

nonisolated struct NotchWords: Equatable {
    var small = ""
    var big: String

    static let greeting = "what do you need?"

    enum Phase: Equatable { case resting, listening, thinking, answering }

    @MainActor static func phase(_ state: CompanionState, streaming: String) -> Phase {
        switch state {
        case .listening: return .listening
        case .finalizingTranscript: return .thinking
        case .capturingContext, .thinking: return streaming.isEmpty ? .thinking : .answering
        case .speaking, .guiding: return .answering
        case .idle, .error, .agentRunning, .waitingForApproval: return streaming.isEmpty ? .resting : .answering
        }
    }

    /// - Parameters:
    ///   - heard: the words picked up so far, while the microphone is on
    ///   - live: the reply being streamed or spoken right now
    @MainActor static func talk(phase: Phase, heard: String, live: String, exchange: NotchExchange?) -> Self {
        let question = exchange?.question.map { oneLine($0.visibleText) } ?? ""
        switch phase {
        case .listening:
            return Self(big: heard.isEmpty ? "go on" : heard)
        case .thinking:
            return Self(small: "thinking", big: heard.isEmpty ? (question.isEmpty ? "one second" : question) : heard)
        case .answering where !live.isEmpty:
            return Self(small: question, big: live)
        case .answering, .resting:
            let answer = exchange?.answer.map { readable($0.visibleText) } ?? ""
            if !answer.isEmpty { return Self(small: question, big: answer) }
            // Asked, but the reply was stopped or never came.
            return question.isEmpty ? Self(big: greeting) : Self(small: "no answer yet", big: question)
        }
    }

    /// A reply as words: no reel or card source, no Markdown marks.
    @MainActor static func readable(_ text: String) -> String {
        CaptionText.display(GuidedReplyParser.strippingMarkdownEmphasis(ChatReelParser.liftingReels(from: text)))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func oneLine(_ text: String, limit: Int = 160) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? line.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    /// Short answers are said big. Long ones step down so they can be read.
    static func size(for text: String) -> CGFloat {
        switch text.count {
        case ..<110: return 29
        case ..<240: return 21
        default: return 16
        }
    }
}

/// One line on a job's list. There is no "to do" state: HeyMate does not
/// know a job's remaining steps, so the notch never pretends to.
nonisolated struct NotchJobStep: Equatable, Identifiable {
    let id: Int
    let text: String
    let isDone: Bool

    /// The last few things the job did, then what it is doing now.
    static func list(for run: AgentRun, limit: Int = 4) -> [Self] {
        var lines: [String] = []
        for entry in run.activity where entry.kind == .progress {
            let line = NotchWords.oneLine(entry.text, limit: 90)
            if !line.isEmpty, lines.last != line { lines.append(line) }
        }
        let now = NotchWords.oneLine(run.latestAction, limit: 90)
        if !run.status.isTerminal, !now.isEmpty {
            if lines.last == now { lines.removeLast() }
        }
        var steps = lines.suffix(run.status.isTerminal ? limit : limit - 1).map { ($0, true) }
        if !run.status.isTerminal { steps.append((now.isEmpty ? run.statusLine : now, false)) }
        return steps.enumerated().map { Self(id: $0.offset, text: $0.element.0, isDone: $0.element.1) }
    }

    /// How many finished steps the small marks show, capped to what fits.
    static func marks(for run: AgentRun, limit: Int = 3) -> Int {
        min(limit, list(for: run, limit: limit + 1).filter(\.isDone).count)
    }
}

nonisolated extension AgentRun {
    var statusLine: String {
        switch status {
        case .queued: return "about to start"
        case .planning: return "making a plan"
        case .awaitingPlanApproval, .waitingForApproval: return "needs you"
        case .running: return "working"
        case .succeeded: return "just finished"
        case .failed: return "didn't work"
        case .cancelled: return "stopped"
        }
    }
}

/// Something only the person can settle.
nonisolated enum NotchAsk: Equatable, Identifiable {
    case run(AgentRun)
    case inbox(MateInboxItem)

    var id: UUID {
        switch self {
        case .run(let run): return run.id
        case .inbox(let item): return item.id
        }
    }

    var date: Date {
        switch self {
        case .run(let run): return run.createdAt
        case .inbox(let item): return item.createdAt
        }
    }

    var title: String {
        switch self {
        case .run(let run): return NotchWords.oneLine(run.title, limit: 70)
        case .inbox(let item):
            switch item.kind {
            case .question(let prompt, _, _): return NotchWords.oneLine(prompt, limit: 200)
            case .signIn(let site, _, _, _): return "sign in to \(site)?"
            case .routineFailed(_, let summary), .appliedChange(let summary, _): return NotchWords.oneLine(summary, limit: 200)
            case .proposal(let proposal): return NotchWords.oneLine(proposal.title, limit: 200)
            }
        }
    }

    /// Typed or spoken words can answer it. Approvals never can: a yes to
    /// real work is a click on the card that shows it.
    var takesWords: Bool {
        guard case .inbox(let item) = self else { return false }
        switch item.kind {
        case .question, .routineFailed: return true
        case .signIn, .appliedChange, .proposal: return false
        }
    }

    /// Oldest first, so nothing waits behind newer asks forever.
    static func all(runs: [AgentRun], inbox: [MateInboxItem]) -> [Self] {
        (runs.filter { $0.status.needsUser }.map(Self.run)
            + inbox.filter { $0.isPendingAttention && $0.proposal == nil }.map(Self.inbox))
            .sorted { $0.date < $1.date }
    }
}

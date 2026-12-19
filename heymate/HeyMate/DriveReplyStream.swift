//
//  DriveReplyStream.swift
//  HeyMate
//
//  Streamed drive steps. A drive step through the agent costs about three
//  seconds, and most of that is waiting for the whole reply. The model may
//  now write a few more JSON actions after the first when it is sure of
//  them, and the drive acts on each action as soon as its closing brace
//  arrives instead of waiting for the reply to end.
//
//  Safety stays where it was: every streamed step is moved onto a fresh
//  snapshot of the window and vetted against it like any other step. A
//  step whose element is gone, renamed or no longer unique ends the stream
//  and the model is asked again. A streamed "done" or "blocked" is never
//  trusted, because it was written before the earlier steps ran.
//
//  `defaults write <bundle> heymate.drive.streamedStepsDisabled -bool YES`
//  turns it off, for A/B timing.
//

import Foundation

/// The pure parts: finding finished actions in a reply that is still
/// arriving, and carrying a step onto the window as it is now.
nonisolated enum DriveStreamedSteps {
    /// Follow-up steps one reply may supply before the model is asked again.
    static let maximumFollowUps = 8

    /// Every complete top-level JSON object in `text`, in order. A trailing
    /// object that is still being written is left out. Braces inside
    /// strings don't count.
    static func completeObjects(in text: String) -> [String] {
        var objects: [String] = []
        var depth = 0
        var start: String.Index?
        var inString = false
        var escaped = false
        for index in text.indices {
            let character = text[index]
            if inString {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                continue
            }
            switch character {
            case "\"":
                if start != nil { inString = true }
            case "{":
                if depth == 0 { start = index }
                depth += 1
            case "}":
                guard depth > 0 else { continue }
                depth -= 1
                if depth == 0, let begin = start {
                    let candidate = String(text[begin...index])
                    if let data = candidate.data(using: .utf8),
                       (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
                        objects.append(candidate)
                    }
                    start = nil
                }
            default:
                break
            }
        }
        return objects
    }

    /// Whether `objects` carries on from what was already handed out. When
    /// it doesn't, the reply restarted and its later steps can't be trusted.
    static func continues(_ emitted: [String], with objects: [String]) -> Bool {
        objects.count >= emitted.count && zip(emitted, objects).allSatisfy { $0 == $1 }
    }

    /// `decision` was written against `origin`; returns the same step on
    /// `current`, or nil when it can't be carried over safely.
    static func rebase(_ decision: DriveDecision, from origin: DriveSnapshot, onto current: DriveSnapshot) -> DriveDecision? {
        func carry(_ token: Int) -> Int? {
            guard let before = origin.elements.first(where: { $0.token == token }) else { return nil }
            let key = normalized(before.label)
            guard !key.isEmpty else { return nil }
            let matches = current.elements.filter { $0.role == before.role && normalized($0.label) == key }
            return matches.count == 1 ? matches[0].token : nil
        }
        switch decision {
        case .press(let token):
            return carry(token).map { .press(token: $0) }
        case .type(let token, let text, let submit):
            guard let token else {
                // Typing into "the focused field" only holds while one is focused.
                return current.elements.contains(where: { $0.isFocused && $0.isTextEntry }) ? decision : nil
            }
            return carry(token).map { .type(token: $0, text: text, submit: submit) }
        case .drag(let fromToken, let toToken):
            guard let from = carry(fromToken), let to = carry(toToken) else { return nil }
            return .drag(fromToken: from, toToken: to)
        case .setValue(let token, let value):
            return carry(token).map { .setValue(token: $0, value: value) }
        case .key, .scroll, .openApplication, .wait:
            return decision
        case .clickPoint, .done, .blocked:
            return nil
        }
    }

    static func normalized(_ label: String) -> String {
        label.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200E}\u{200F}")))
            .lowercased()
    }
}

/// One model reply as it arrives: hands out each finished action once.
@MainActor
final class DriveReplyStream {
    /// The whole reply, once it has ended.
    private(set) var reply: String?
    private var failure: Error?
    private var available: [String] = []
    private var emitted: [String] = []
    private var restarted = false
    private var stopped = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var task: Task<Void, Never>?

    init(decider: any DriveStepDeciding, systemPrompt: String, prompt: String, images: [(data: Data, label: String)]) {
        task = Task { [weak self] in
            do {
                let text = try await decider.decide(
                    systemPrompt: systemPrompt, prompt: prompt, images: images,
                    onPartialReply: { [weak self] partial in self?.receive(partial) }
                )
                self?.end(text: text, error: nil)
            } catch {
                self?.end(text: nil, error: error)
            }
        }
    }

    /// The next finished action, waiting for it if the reply is still
    /// coming. Nil once the reply has no more, or it restarted. Throws the
    /// model's error only when nothing was handed out yet.
    func nextObject() async throws -> String? {
        while true {
            try Task.checkCancellation()
            if restarted || stopped { return nil }
            if available.count > emitted.count {
                let next = available[emitted.count]
                emitted.append(next)
                return next
            }
            if reply != nil {
                if let failure, emitted.isEmpty { throw failure }
                return nil
            }
            await waitForChange()
        }
    }

    /// The whole reply, waiting for it to end.
    func wholeReply() async throws -> String {
        while reply == nil {
            try Task.checkCancellation()
            await waitForChange()
        }
        if let failure { throw failure }
        return reply ?? ""
    }

    /// Stops handing out steps and waits for the model call to wind down,
    /// so the next call never overlaps it.
    func stop() async {
        cancel()
        await task?.value
    }

    /// Stops handing out steps without waiting.
    func cancel() {
        stopped = true
        task?.cancel()
        wakeWaiters()
    }

    private func receive(_ partial: String) {
        guard reply == nil else { return }
        take(DriveStreamedSteps.completeObjects(in: partial))
    }

    private func end(text: String?, error: Error?) {
        if let text { take(DriveStreamedSteps.completeObjects(in: text)) }
        failure = error
        reply = text ?? ""
        wakeWaiters()
    }

    private func take(_ objects: [String]) {
        guard !restarted else { return }
        if DriveStreamedSteps.continues(available, with: objects) {
            available = objects
        } else if emitted.isEmpty {
            // Text before the real reply was replaced; nothing acted on it yet.
            available = objects
        } else if !DriveStreamedSteps.continues(emitted, with: objects) {
            restarted = true
        } else {
            available = objects
        }
        wakeWaiters()
    }

    private func waitForChange() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || stopped || reply != nil || available.count > emitted.count {
                    continuation.resume()
                } else {
                    waiters.append(continuation)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.wakeWaiters() }
        }
    }

    private func wakeWaiters() {
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}

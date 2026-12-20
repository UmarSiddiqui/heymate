//
//  InputLease.swift
//  HeyMate
//
//  One acting job at a time. Whatever clicks, types or presses keys for
//  the person (a drive, a run of guided actions, a single computer-control
//  action) holds this lease while it acts, so two jobs never move the
//  mouse or type over each other. A job that finds the lease taken waits a
//  moment, then gives up with a sentence saying who has it.
//
//  Reading the screen needs no lease.
//

import Foundation

/// Who holds the mouse and keyboard, and since when.
nonisolated struct InputLeaseHolder: Equatable, Sendable {
    let id: UUID
    /// What the person would call the job, e.g. "a drive in Mail".
    let owner: String
    let since: Date
}

/// The lease the current task is acting under, so an action inside a run
/// that already holds it doesn't wait on itself.
nonisolated enum InputLeaseContext {
    @TaskLocal static var holder: InputLeaseHolder?
}

final class InputLease {
    static let shared = InputLease()

    /// How long a job waits for another job's action to finish.
    nonisolated static let defaultWait: Duration = .seconds(3)
    nonisolated static let pollInterval: Duration = .milliseconds(50)

    private(set) var holder: InputLeaseHolder?
    /// How long `acquire` waits when the caller doesn't say.
    var wait: Duration

    init(wait: Duration = InputLease.defaultWait) {
        self.wait = wait
    }

    /// Takes the lease, waiting up to `wait` for the current holder to let
    /// go. Returns nil when someone else still has it. A task already acting
    /// under the lease gets it back at once.
    func acquire(owner: String, waitingUpTo wait: Duration? = nil) async -> InputLeaseHolder? {
        if let current = InputLeaseContext.holder, current == holder { return current }
        let deadline = ContinuousClock.now + (wait ?? self.wait)
        while holder != nil {
            guard ContinuousClock.now < deadline, !Task.isCancelled else {
                HeyMateLog.log("🔒 Input: \(owner) refused, \(holder?.owner ?? "another job") is acting")
                return nil
            }
            try? await Task.sleep(for: Self.pollInterval)
        }
        let lease = InputLeaseHolder(id: UUID(), owner: owner, since: Date())
        holder = lease
        return lease
    }

    /// Lets go. Only the holder can release, and a re-entered lease is
    /// released by whoever took it first.
    func release(_ lease: InputLeaseHolder) {
        guard holder == lease, InputLeaseContext.holder != lease else { return }
        holder = nil
    }

    /// Runs `body` holding the lease. Returns nil without running it when
    /// another job has the mouse and keyboard.
    func withLease<T>(
        owner: String,
        waitingUpTo wait: Duration? = nil,
        _ body: () async throws -> T
    ) async rethrows -> T? {
        guard let lease = await acquire(owner: owner, waitingUpTo: wait) else { return nil }
        if InputLeaseContext.holder == lease { return try await body() }
        defer { release(lease) }
        return try await InputLeaseContext.$holder.withValue(lease) {
            try await body()
        }
    }

    /// What a refused job says, to the person or to the model.
    nonisolated static func busyMessage(holder: String?) -> String {
        let who = holder.map { " (\($0))" } ?? ""
        return "Another heyMate task\(who) is using the mouse and keyboard right now, so nothing was clicked or typed. Try again once it has finished."
    }

    var busyMessage: String { Self.busyMessage(holder: holder?.owner) }
}

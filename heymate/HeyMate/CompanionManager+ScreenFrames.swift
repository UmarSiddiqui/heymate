//
//  CompanionManager+ScreenFrames.swift
//  HeyMate
//
//  Sends a running turn only the screen pictures it hasn't seen. A
//  follow-up that joins the turn compares each new picture with the last
//  one the turn was sent for the same display; an unchanged one is left
//  out and the agent is told so, since it still has the earlier picture.
//
//  New turns, drives and dictation always get fresh pictures: each of them
//  starts without the earlier ones, so leaving a picture out there would
//  leave the AI blind.
//

import CoreGraphics
import Foundation

extension CompanionManager {
    /// Starts a turn's record of the pictures it was sent. The grey copies
    /// are made off the main thread; a follow-up that arrives before
    /// they're ready simply sends every picture.
    func rememberScreenPicturesSent(_ captures: [ScreenSnapshot], session: UUID, turn: ObjectIdentifier) {
        let generation = (sentScreenFrames[session]?.generation ?? 0) + 1
        sentScreenFrames[session] = SentScreenFrames(turn: turn, generation: generation, frames: [:])
        guard !captures.isEmpty, !UserDefaults.standard.bool(forKey: ScreenFrameChange.resendUnchangedKey) else { return }
        Task { [weak self] in
            let fingerprints = await Self.screenFingerprints(captures)
            guard let self, var record = self.sentScreenFrames[session],
                  record.turn == turn, record.generation == generation else { return }
            record.frames = fingerprints
            self.sentScreenFrames[session] = record
        }
    }

    /// The pictures a follow-up into the running turn should attach: every
    /// picture that changed, every picture the turn hasn't had for that
    /// display, and the display the person pointed at.
    func screenPicturesToSend(_ captures: [ScreenSnapshot], alwaysSend selectedFrame: CGRect?,
                              session: UUID) async -> [ScreenSnapshot] {
        guard !captures.isEmpty, !UserDefaults.standard.bool(forKey: ScreenFrameChange.resendUnchangedKey),
              let completion = currentResponseCompletion, !completion.didComplete else { return captures }
        let fingerprints = await Self.screenFingerprints(captures)
        let turn = ObjectIdentifier(completion)
        // Read after the wait: the turn's own record may have just arrived.
        var record = sentScreenFrames[session].flatMap { $0.turn == turn ? $0 : nil }
            ?? SentScreenFrames(turn: turn, generation: 0, frames: [:])
        var fresh: [ScreenSnapshot] = []
        for capture in captures {
            let key = ScreenFrameChange.key(for: capture)
            let pointedAt = selectedFrame != nil && capture.displayFrame == selectedFrame
            if !pointedAt, ScreenFrameChange.isUnchanged(fingerprints[key], comparedWith: record.frames[key]) {
                continue
            }
            fresh.append(capture)
            record.frames[key] = fingerprints[key]
        }
        record.generation += 1
        sentScreenFrames[session] = record
        if fresh.count < captures.count {
            HeyMateLog.log("📸 Talk steer: \(captures.count - fresh.count) unchanged screen picture(s) not sent again")
        }
        return fresh
    }

    @concurrent
    nonisolated static func screenFingerprints(_ captures: [ScreenSnapshot]) async -> [String: ScreenFrameFingerprint] {
        var fingerprints: [String: ScreenFrameFingerprint] = [:]
        for capture in captures {
            if let fingerprint = ScreenFrameChange.fingerprint(of: capture) {
                fingerprints[fingerprint.key] = fingerprint
            }
        }
        return fingerprints
    }
}

//
//  GlobalShortcutMonitor.swift
//  HeyMate
//
//  Watches one held-key chord system-wide while HeyMate is in the
//  background and publishes press and release. Every monitor listens on
//  `SharedKeyboardTap`, so Talk, Dictate, spatial select and chat cost one
//  event tap between them instead of one each.
//
//  The chord is asked for on every event, so a change in Settings takes
//  effect on the next key press without restarting anything.
//

import AppKit
import Combine
import CoreGraphics

final class GlobalShortcutMonitor: SharedKeyboardTapListener, KeyboardShortcutChannel {
    let shortcutTransitionPublisher = PassthroughSubject<PushToTalkShortcut.Transition, Never>()

    private let currentOption: () -> PushToTalkShortcut.Option
    private let isVoiceOverEnabled: () -> Bool
    private var isHeld = false
    private var isVoiceOverGesture = false
    private static let voiceOverModifiers: CGEventFlags = [.maskControl, .maskAlternate]
    /// Safety net for a missed key-up: while the chord is held, polls the
    /// live keyboard and synthesizes the release once the keys are up.
    private var releaseWatchdog: Timer?
    /// A press waiting out its option's `holdDelay`. Another key or a
    /// release in that window cancels it, so Fn + arrow or a quick Fn tap
    /// never starts dictation.
    private var pendingPress: DispatchWorkItem?

    init(
        isVoiceOverEnabled: @escaping () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled },
        optionProvider: @escaping () -> PushToTalkShortcut.Option = { PushToTalkShortcut.talk }
    ) {
        self.isVoiceOverEnabled = isVoiceOverEnabled
        currentOption = optionProvider
    }

    /// Safe to call repeatedly (the permission poller does): an already
    /// running monitor keeps its state, so a held chord is not dropped.
    func start() {
        SharedKeyboardTap.shared.add(self)
    }

    func stop() {
        SharedKeyboardTap.shared.remove(self)
        cancelPendingPress()
        stopWatchdog()
        isHeld = false
        isVoiceOverGesture = false
    }

    func keyboardTapReceived(_ eventType: CGEventType, keyCode: UInt16, flags: CGEventFlags) {
        if isReservedForVoiceOver(flags) {
            cancelPendingPress()
            releaseShortcut()
            return
        }
        let option = currentOption()
        if pendingPress != nil {
            // Waiting to see whether this is a hold. Any key or a change of
            // modifiers means it was part of something else.
            if eventType == .keyDown || eventType == .flagsChanged {
                cancelPendingPress()
            } else {
                return
            }
        }
        let transition = PushToTalkShortcut.transition(
            for: eventType,
            keyCode: keyCode,
            modifierFlagsRawValue: flags.rawValue,
            wasHeld: isHeld,
            option: option
        )
        switch transition {
        case .none:
            return
        case .pressed:
            if option.holdDelay > 0 {
                schedulePress(after: option.holdDelay)
                return
            }
            isHeld = true
            startWatchdog()
        case .released:
            releaseShortcut()
            return
        }
        shortcutTransitionPublisher.send(transition)
    }

    private func schedulePress(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingPress != nil else { return }
            self.pendingPress = nil
            guard PushToTalkShortcut.isHeld(self.currentOption()) else { return }
            self.isHeld = true
            self.startWatchdog()
            self.shortcutTransitionPublisher.send(.pressed)
        }
        pendingPress = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelPendingPress() {
        pendingPress?.cancel()
        pendingPress = nil
    }

    /// Key-ups that arrive while the tap is disabled are lost for good.
    func keyboardTapResumed() {
        releaseIfNoLongerHeld()
    }

    private func releaseIfNoLongerHeld() {
        guard isHeld else { return }
        let flags = CGEventSource.flagsState(.combinedSessionState)
        if isReservedForVoiceOver(flags) || !PushToTalkShortcut.isHeld(currentOption()) {
            releaseShortcut()
        }
    }

    private func isReservedForVoiceOver(_ flags: CGEventFlags) -> Bool {
        let modifiers = Self.voiceOverModifiers
        // Releasing one modifier can leave a different configured chord
        // down, so keep the gesture reserved until both modifiers are up.
        let isVoiceOverChord = flags.contains(modifiers) || (isVoiceOverGesture && !flags.isDisjoint(with: modifiers))
        isVoiceOverGesture = isVoiceOverChord && isVoiceOverEnabled()
        return isVoiceOverGesture
    }

    private func releaseShortcut() {
        guard isHeld else { return }
        isHeld = false
        stopWatchdog()
        shortcutTransitionPublisher.send(.released)
    }

    private func startWatchdog() {
        releaseWatchdog?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.releaseIfNoLongerHeld()
        }
        RunLoop.main.add(timer, forMode: .common)
        releaseWatchdog = timer
    }

    private func stopWatchdog() {
        releaseWatchdog?.invalidate()
        releaseWatchdog = nil
    }
}

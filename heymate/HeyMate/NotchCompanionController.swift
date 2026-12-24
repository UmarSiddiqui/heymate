//
//  NotchCompanionController.swift
//  HeyMate
//
//  Ambient presence anchored to the MacBook notch. The
//  collapsed surface is a small black tab over the camera housing showing
//  the companion's live state (idle dot → listening waveform → thinking
//  pulse → speaking rings). The tab is interactive:
//
//    • Hover the tab → the card opens after a short intent delay. Users can
//      disable open-on-hover and keep click-only expansion in Settings.
//    • Click the tab → the Home/Agents card drops below the notch, pinned.
//    • Press ctrl+command (configurable) → a compact chat drops from the
//      notch, pinned, with the composer focused. Press again or Escape
//      collapses it. Hover/click still opens the full Home/Agents card.
//
//  Window recipe mirrors proven notch apps (boring.notch): level above the
//  menu bar (.mainMenu + 3), floating non-activating panels, forced dark
//  appearance, stationary across Spaces — plus exact notch geometry derived
//  from NSScreen so the tab merges with the camera housing on any model.
//
//  Two panels cooperate: the collapsed tab hands identical notch pixels to
//  the expanded panel, whose real frame, unified surface, rim, corners, and
//  shadow grow together from top centre. The tab is ordered out while the
//  card is visible (see `presentSurface`).
//

import AppKit
import Combine
import Darwin
import QuartzCore
import SwiftUI

extension Notification.Name {
    /// Collapse the expanded notch card. Posted when a talk/dictate/spatial
    /// session starts, onboarding begins, or the user sends a typed message
    /// so the card does not cover the screen during the interaction.
    static let heyMateDismissPanel = Notification.Name("heyMateDismissPanel")

    /// User started dragging HeyMate.app toward System Settings. Fade the
    /// notch card and let mouse events pass through so the drop can land.
    static let heyMatePrivacyDragDidBegin = Notification.Name("heyMatePrivacyDragDidBegin")
    static let heyMatePrivacyDragDidEnd = Notification.Name("heyMatePrivacyDragDidEnd")
}

@MainActor
final class NotchCompanionController {

    /// How long the pointer must rest on the collapsed tab before the card
    /// opens. Short enough to feel attached to the pointer, long enough to
    /// ignore a fast trip across the menu bar.
    private static let hoverExpandDelayMilliseconds = UInt64(NotchLayoutMath.hoverPreparationDuration * 1_000)

    /// UserDefaults key for "hovering the notch opens the card". New installs
    /// default ON, matching the direct expansion model used by Boring Notch.
    nonisolated static let hoverOpensCardPreferenceKey = "notchHoverOpensCard"

    static var hoverOpensCard: Bool {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: hoverOpensCardPreferenceKey) != nil else { return true }
            return defaults.bool(forKey: hoverOpensCardPreferenceKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: hoverOpensCardPreferenceKey) }
    }

    /// Grace window after the pointer leaves the UNPINNED card before it
    /// auto-collapses. Absorbs the two ways a pointer "briefly" leaves the
    /// card in practice: crossing the hairline seam between tab and card,
    /// and overshooting the card's bottom edge mid-scroll.
    private static let mouseExitCollapseGraceMilliseconds: UInt64 = 120

    private var pillPanel: NSPanel?
    private var expandedPanel: NSPanel?
    private var floatingHomeBackdrop: OverlayWindow?
    private let floatingHomeAnimator = NotchFrameAnimator()
    private var isFloatingWorkspace = false
    /// The Today deck is spread out and the home is at its wide size.
    private var homeSpread = false
    /// What the open notch holds: its one panel, or today's ideas dealt out
    /// across the screen.
    private enum HomeContent: Equatable { case talk, deck }
    private let homeState = NotchHomeState()
    private var homeContent: HomeContent = .talk
    private var installedHomeContent: HomeContent?
    /// The pointer is on the talk panel or one of its notes. Its window is
    /// wider than what is drawn, so the window's own bounds can't tell.
    private var isPointerOnTalkHome = false
    private var talkContentHeight: CGFloat = 0
    /// The talk window is as tall as its content only while it drops out of
    /// the notch and goes back in. In between it has all the room there is.
    private var talkWindowHasAllRoom = false
    private let homeSizing = NotchHomeSizing(size: NotchHomeLayout.restingSize)

    /// Menu-bar home for displays with no notch when the user picks menu-bar
    /// placement instead of a fake notch.
    private var statusItem: NSStatusItem?
    private var placementObserver: AnyCancellable?

    /// With several displays the notch lives on the one being worked on: the
    /// display under the cursor, when it can host a notch. Only moves while
    /// collapsed, so an open card never jumps screens under the user.
    private var followedDisplayID: CGDirectDisplayID?
    private var cursorDisplayMonitor: Any?

    /// Single source of truth for everything the collapsed tab renders.
    /// Handed to the hosting view once at construction; afterwards the
    /// controller mutates its properties and SwiftUI diffs normally. This
    /// replaces the old pattern of assigning a fresh `rootView` on every
    /// audio tick, which rebuilt the entire view graph 12 times a second.
    private let pillModel = NotchPillModel()
    private var compactStatus = NotchCompactStatus()
    private var compactStatusExpiryTask: Task<Void, Never>?
    private var todayCountExpiryTask: Task<Void, Never>?
    private var compactStatusExpiry: Date?

    /// SwiftUI owns silhouette/rim/content staging while AppKit owns the
    /// matching top-anchored panel frame on the same display-link clock.
    private let surfaceTransitionModel = NotchSurfaceTransitionModel()

    /// Live mic power subscription. Only alive while the pipeline is
    /// actually listening — an idle menu-bar app should not be running a
    /// Combine chain at all.
    private var audioPowerCancellable: AnyCancellable?

    private var cancellables: Set<AnyCancellable> = []
    private var screenParametersObserver: NSObjectProtocol?
    private var dismissCardObserver: NSObjectProtocol?
    private var privacyDragBeginObserver: NSObjectProtocol?
    private var privacyDragEndObserver: NSObjectProtocol?
    private var menuTrackingObservers: [NSObjectProtocol] = []
    /// A pull-down or its submenu is open. Menus are separate windows, so
    /// moving into one must not count as leaving the notch.
    private var isMenuTracking = false
    private var expandedPanelAlphaBeforePrivacyDrag: CGFloat = 1
    private weak var companionManager: CompanionManager?

    // MARK: Interaction state machine

    /// True while the expanded card is on screen (the tab is ordered out).
    private var isExpanded = false {
        didSet {
            guard pillModel.isPanelOpen != isExpanded else { return }
            withAnimation(prefersReducedMotion ? nil : .easeOut(duration: 0.12)) { pillModel.isPanelOpen = isExpanded }
        }
    }
    private var hasDeferredConnectionSuggestion = false

    /// Pinned cards ignore the mouse-exit grace timer and stay open until
    /// explicitly closed (a second tab click or the card's close button).
    private var isPinned = false
    private var isAboutPopoverPresented = false

    /// The popover is a separate AppKit window. Its clicks and pointer exits
    /// must not dismiss the notch that owns its controls before mouse-up.
    func setAboutPopoverPresented(_ presented: Bool) {
        isAboutPopoverPresented = presented
        if presented { cancelPendingGraceCollapse() }
    }

    /// Cancelable hover→expand delay. Canceled when the pointer exits the
    /// tab before the delay elapses.
    private var pendingHoverExpandTask: Task<Void, Never>?
    private var pendingClickOpenTask: Task<Void, Never>?

    /// Cancelable collapse-after-mouse-exit delay. Canceled when the pointer
    /// re-enters the card within the grace window.
    private var pendingGraceCollapseTask: Task<Void, Never>?

    /// Vsync-driven frame animator — compact activity resizing and the card's
    /// real expand/collapse frame growth. Replaced a `Task.sleep(16.6 ms)` loop
    /// that assumed a 60 Hz display and landed its `setFrame` calls at
    /// arbitrary points inside each refresh, which is what made the morph
    /// look steppy on ProMotion. See `NotchFrameAnimator` below.
    private let frameAnimator = NotchFrameAnimator()

    /// True while a morph is running. Hover-expand is ignored during this
    /// so a second trigger can't pile animations on top of each other.
    private var isTransitioning = false

    /// Set only while a hover card folds away because the pointer left it.
    /// Moving back onto the shrinking card reverses it from wherever it is,
    /// instead of finishing the fold and making the person hover again.
    /// Deliberate closes (click, Escape, close button) never set this.
    private var catchableCollapseSurface: NotchPresentedSurface?

    /// Escape / click-outside dismissal, installed only while the card is on
    /// screen. Without these a pinned card has exactly two exits (its close
    /// button and a second tab click) — and the tab is ordered out while the
    /// card is up, so in practice a click anywhere else left it stuck open.
    private var escapeKeyMonitor: Any?
    private var outsideClickMonitor: Any?
    private var localOutsideClickMonitor: Any?
    /// Where an outside mouse-down landed while the full chat was up. The
    /// full chat closes on the matching mouse-up only if the pointer barely
    /// moved, so dragging a file from Finder into the chat keeps it open.
    private var fullChatOutsidePressLocation: NSPoint?

    /// Visual-only hover on the collapsed tab — does not change window frame.
    private var isPillHovered = false

    /// Full Home card vs compact chat. Hover/click uses the full card;
    /// ctrl+command uses compact chat.
    private var presentedSurface: NotchPresentedSurface = .fullCard

    /// The person closed the notch caption; it stays closed until this
    /// reply's caption clears.
    private var isCaptionDismissed = false
    private static let captionFont: NSFont = {
        let plain = NSFont.systemFont(ofSize: 17, weight: .semibold)
        return plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 17) } ?? plain
    }()

    /// Remembered sheet size. Dragging an edge updates it; a double-click
    /// restores `NotchHomeSize.standard`.
    private var homeSize = NotchHomeSize.stored()
    /// The full chat keeps its own size: it is a different, bigger surface.
    private var chatSize = NotchHomeSize.storedChat()
    private var resizeBaseline: NotchHomeSize?

    /// Toggled from the panel; persists via UserDefaults. Re-evaluated on
    /// every show attempt so display changes are handled naturally.
    static var isEnabled: Bool {
        get {
            UserDefaults.standard.object(forKey: "showNotchCompanion") == nil
                ? true
                : UserDefaults.standard.bool(forKey: "showNotchCompanion")
        }
        set { UserDefaults.standard.set(newValue, forKey: "showNotchCompanion") }
    }

    func start(companionManager: CompanionManager) {
        self.companionManager = companionManager
        followedDisplayID = Self.displayID(of: Self.screenUnderCursor())
        showIfPossible()
        startFollowingCursorDisplay()
        observeStateChanges()
        NotchUsageStore.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                pillModel.hasUsage = !NotchUsageStore.shared.idleProviders.isEmpty
                pillModel.usageProviderCount = NotchUsageStore.shared.idleProviders.count
                let reducedMotion = prefersReducedMotion
                if pillModel.reducesMotion != reducedMotion { pillModel.reducesMotion = reducedMotion }
                syncPillFrameToModel()
            }.store(in: &cancellables)
        pillModel.hasUsage = !NotchUsageStore.shared.idleProviders.isEmpty
        pillModel.usageProviderCount = NotchUsageStore.shared.idleProviders.count
        syncPillFrameToModel()

        Publishers.CombineLatest3(companionManager.$agentRuns, MateInboxStore.shared.$items,
                                  companionManager.connectorToolCoordinator.$pendingRequest)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] runs, items, request in
                guard let self else { return }
                let waiting = NotchAsk.all(runs: runs, inbox: items).count + (request == nil ? 0 : 1)
                let marks = runs.filter { !$0.status.isTerminal && !$0.status.needsUser }
                    .max { $0.createdAt < $1.createdAt }.map { NotchJobStep.marks(for: $0) }
                if pillModel.waitingCount != waiting { pillModel.waitingCount = waiting }
                if pillModel.jobMarks != marks { pillModel.jobMarks = marks }
                syncPillFrameToModel()
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(MateInboxStore.shared.$items, companionManager.$mates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] items, mates in
                self?.updateTodayCount(items: items, mates: mates)
            }
            .store(in: &cancellables)

        placementObserver = AppPresencePreferences.shared.$noNotchPlacement
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.collapseAndUnpin(animated: false)
            }

        // Displays reconnect/resolution change/sleep-wake → collapse back to
        // the tab and re-place it (collapseAndUnpin re-runs placement for
        // both surfaces). didChangeScreenParameters is what notch apps
        // observe — it fires reliably on display config changes, unlike
        // per-window notifications. Collapsing first guarantees neither
        // surface is left parked at a stale frame on a screen that changed
        // underneath it.
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, screenParametersObserver != nil else { return }
                collapseAndUnpin(animated: false)
            }
        }

        dismissCardObserver = NotificationCenter.default.addObserver(
            forName: .heyMateDismissPanel,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, dismissCardObserver != nil else { return }
                collapseAndUnpin()
            }
        }

        privacyDragBeginObserver = NotificationCenter.default.addObserver(
            forName: .heyMatePrivacyDragDidBegin,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, privacyDragBeginObserver != nil else { return }
                setPrivacyDragChrome(active: true)
            }
        }

        menuTrackingObservers = [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setMenuTracking(name == NSMenu.didBeginTrackingNotification)
                }
            }
        }

        privacyDragEndObserver = NotificationCenter.default.addObserver(
            forName: .heyMatePrivacyDragDidEnd,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, privacyDragEndObserver != nil else { return }
                setPrivacyDragChrome(active: false)
            }
        }
    }

    /// Drops the Home/Agents card open and pins it. Used on first launch
    /// (and whenever permissions are missing) so setup is visible without
    /// the old menu-bar panel.
    func expandPinned() {
        presentSurface(.fullCard, pinned: true)
    }

    /// Let a deliberate shortcut enter a passive prompt without activating HeyMate.
    func focusPassiveConnectionSuggestion() -> Bool {
        guard isExpanded, presentedSurface == .connectorSuggestion,
              let expandedPanel, expandedPanel.isVisible, !expandedPanel.isKeyWindow else { return false }
        expandedPanel.makeKey()
        guard expandedPanel.isKeyWindow else { return false }
        surfaceTransitionModel.requestConnectionKeyboardFocus()
        return true
    }

    /// Press ctrl+command: open the notch ready to type (or collapse it if
    /// that's already what's showing). Always pinned so typing isn't interrupted
    /// by a mouse-exit collapse.
    func toggleCompactChat() {
        if isTalkHomeOpen || (isExpanded && presentedSurface == .compactChat && expandedPanel?.isVisible == true) {
            collapseAndUnpin()
        } else if companionManager?.hasCompletedOnboarding == true {
            // One notch: typing happens where talking does.
            companionManager?.focusMainHeyMateForShortcut()
            companionManager?.activateConnectorsIfNeeded()
            homeContent = .talk
            homeState.page = .talk
            presentSurface(.fullCard, pinned: true)
        } else {
            companionManager?.focusMainHeyMateForShortcut()
            companionManager?.activateConnectorsIfNeeded()
            presentSurface(.compactChat, pinned: true)
        }
    }

    private func updateTodayCount(items: [MateInboxItem], mates: [Mate]) {
        let proposals = MateInboxItem.todayProposals(in: items, for: Set(mates.filter { !$0.archived }.map(\.id)))
        if pillModel.todaySuggestionCount != proposals.count {
            pillModel.todaySuggestionCount = proposals.count
            syncPillFrameToModel()
        }
        todayCountExpiryTask?.cancel()
        todayCountExpiryTask = nil
        guard let expiry = proposals.compactMap({ $0.proposal?.expiresAt }).min() else { return }
        todayCountExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self, let companionManager else { return }
            updateTodayCount(items: MateInboxStore.shared.items, mates: companionManager.mates)
        }
    }

    func stop() {
        // Full teardown — unlike `collapseAndUnpin` (which brings the tab
        // back), dismissing here orders out every surface before the panel
        // references are dropped.
        cancellables.removeAll()
        todayCountExpiryTask?.cancel()
        todayCountExpiryTask = nil
        compactStatusExpiryTask?.cancel()
        compactStatusExpiryTask = nil
        compactStatusExpiry = nil
        compactStatus = NotchCompactStatus()
        placementObserver = nil
        if let cursorDisplayMonitor {
            NSEvent.removeMonitor(cursorDisplayMonitor)
            self.cursorDisplayMonitor = nil
        }
        audioPowerCancellable = nil
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
        if let dismissCardObserver {
            NotificationCenter.default.removeObserver(dismissCardObserver)
            self.dismissCardObserver = nil
        }
        if let privacyDragBeginObserver {
            NotificationCenter.default.removeObserver(privacyDragBeginObserver)
            self.privacyDragBeginObserver = nil
        }
        if let privacyDragEndObserver {
            NotificationCenter.default.removeObserver(privacyDragEndObserver)
            self.privacyDragEndObserver = nil
        }
        menuTrackingObservers.forEach(NotificationCenter.default.removeObserver)
        menuTrackingObservers = []
        isMenuTracking = false
        dismissEverything()
        removeStatusItem()
        pillPanel = nil
        expandedPanel = nil
    }

    func setHidden(_ hidden: Bool) {
        if hidden {
            dismissEverything()
        } else {
            showIfPossible()
        }
    }

    private func observeStateChanges() {
        guard let companionManager else { return }

        // Coarse signals only. Audio power is deliberately NOT in this
        // merge: it fires continuously while listening, and folding it in
        // here is what used to keep the notch repainting during silence.
        Publishers.Merge5(
            companionManager.$state.map { _ in () },
            companionManager.$themeColorHex.map { _ in () },
            companionManager.$isNotchOutlineEnabled.map { _ in () },
            companionManager.$activeNotchActivity.map { _ in () },
            companionManager.$isSilentModeEnabled.map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.refreshContent()
        }
        .store(in: &cancellables)

        companionManager.computerUseCoordinator.$pendingRequest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pendingRequest in
                self?.handleApprovalChanged(isPending: pendingRequest != nil)
            }
            .store(in: &cancellables)

        // A connector card waits inside a running turn; a closed notch hid it
        // behind a beep until the call timed out.
        companionManager.connectorToolCoordinator.$pendingRequest
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] pendingRequest in
                // The chat shows the same card, right where they are.
                if pendingRequest != nil, self?.isChatShowingWork == true { return }
                self?.handleApprovalChanged(isPending: pendingRequest != nil)
            }
            .store(in: &cancellables)

        companionManager.$shouldRevealAgentsTab
            .removeDuplicates()
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if isChatShowingWork {
                    self.companionManager?.shouldRevealAgentsTab = false
                } else {
                    expandPinned()
                }
            }
            .store(in: &cancellables)

        let connectorSuggestion = companionManager.contextualConnectorSuggestionMonitor
        // Browser sign-in may have closed the card while leaving its proposal in place.
        Publishers.Merge(
            connectorSuggestion.$suggestion.removeDuplicates(),
            connectorSuggestion.$connectionConfirmation.removeDuplicates().filter { $0 != nil }
        )
            .receive(on: DispatchQueue.main)
            .sink { [weak self] suggestion in
                self?.handleConnectorSuggestionChange(suggestion)
            }
            .store(in: &cancellables)

        companionManager.$agentRuns
            .map { $0.map(NotchCompactStatus.Snapshot.init(run:)) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshots in
                self?.syncAgentStatus(snapshots)
            }
            .store(in: &cancellables)

        // Main-queue hop: @Published emits before the property is stored.
        Publishers.Merge4(
            companionManager.$cursorCaptionText.removeDuplicates().map { _ in () },
            companionManager.$cursorCaptionProgress.removeDuplicates().map { _ in () },
            companionManager.$cursorCaptionReel.removeDuplicates().map { _ in () },
            NotificationCenter.default.publisher(for: DriveTakeOverOverlay.visibilityDidChange).map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.syncCaption()
        }
        .store(in: &cancellables)
    }

    private func syncAgentStatus(_ snapshots: [NotchCompactStatus.Snapshot]) {
        let wasShowingStatus = pillModel.showsStatusText
        compactStatus.update(snapshots)
        if pillModel.agentStatus != compactStatus.selected {
            pillModel.agentStatus = compactStatus.selected
        }
        if pillModel.activeAgentCount != compactStatus.activeCount {
            pillModel.activeAgentCount = compactStatus.activeCount
        }
        // New words do not change compact geometry. Rechecking a moving frame
        // on every progress event used to restart the same resize animation.
        if wasShowingStatus != pillModel.showsStatusText { syncPillFrameToModel() }

        // One expiry wakeup per completion, no idle polling or repeated replay.
        guard compactStatusExpiry != compactStatus.expiresAt else { return }
        compactStatusExpiryTask?.cancel()
        compactStatusExpiry = compactStatus.expiresAt
        guard let deadline = compactStatus.expiresAt else {
            compactStatusExpiryTask = nil
            return
        }
        compactStatusExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(deadline.timeIntervalSinceNow, 0)))
            guard !Task.isCancelled, let self, let manager = self.companionManager else { return }
            self.syncAgentStatus(manager.agentRuns.map(NotchCompactStatus.Snapshot.init(run:)))
        }
    }

    /// The reply hangs from the notch while it is spoken: opens with the
    /// first words, grows with the text, folds away when the caption clears.
    func syncCaption() {
        guard let companionManager else { return }
        guard !companionManager.cursorCaptionText.isEmpty else {
            DriveTakeOverOverlay.active?.model.caption = ""
            isCaptionDismissed = false
            companionManager.isCursorCaptionHeld = false
            if isExpanded, presentedSurface == .caption {
                collapseAndUnpin()
            }
            return
        }
        // While HeyMate drives an app, the notch caption would sit over that
        // app's menus and toolbar, and the person can't move the mouse to
        // close it without stopping the drive. The words go to the drive
        // pill at the bottom of the screen instead.
        if let drive = DriveTakeOverOverlay.active {
            drive.model.caption = companionManager.cursorCaptionText
            if isExpanded, presentedSurface == .caption {
                collapseAndUnpin(dismissCaption: false)
            }
            return
        }
        guard Self.isEnabled, !isCaptionDismissed, !isTransitioning else { return }
        if companionManager.isDayThreadInFront
            || (!companionManager.isHeyMateTalkTurn && companionManager.isDetachedChatTranscriptVisible) {
            if isExpanded, presentedSurface == .caption {
                collapseAndUnpin(dismissCaption: false)
            }
            return
        }
        if isExpanded {
            if presentedSurface == .caption { fitCaptionToText() }
            return
        }
        // The attached panel already shows the reply in its transcript.
        guard !companionManager.isAttachedDesktopPanelVisible else { return }
        presentSurface(.caption, pinned: true, takesKey: false)
    }

    private func fitCaptionToText() {
        guard let expandedPanel, let screen = currentTargetScreen(),
              let target = frame(for: .caption, screen: screen),
              !framesAreEffectivelyEqual(expandedPanel.frame, target) else { return }
        surfaceTransitionModel.resizedLayoutSize = target.size
        animateFrame(of: expandedPanel, to: target, duration: NotchLayoutMath.pillResizeDuration)
    }

    private func captionTextHeight(_ text: String) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = NotchLayoutMath.captionLineSpacing
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: NotchLayoutMath.captionTextWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: Self.captionFont, .paragraphStyle: paragraph]
        )
        return ceil(bounds.height)
    }

    /// Attach/detach the mic-power subscription so it exists only while the
    /// waveform is on screen. 30 Hz is the ceiling the eye needs for a
    /// 5-bar meter; the previous 80 ms throttle plus a 24 fps TimelineView
    /// was doing the same work twice.
    private func updateAudioPowerSubscription(isListening: Bool) {
        guard isListening else {
            audioPowerCancellable = nil
            pillModel.audioPowerLevel = 0
            return
        }
        guard audioPowerCancellable == nil, let companionManager else { return }
        audioPowerCancellable = companionManager.$currentAudioPowerLevel
            .throttle(for: .milliseconds(33), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] powerLevel in
                self?.pillModel.audioPowerLevel = powerLevel
            }
    }

    private func refreshContent() {
        guard let companionManager else { return }

        let voiceState = companionManager.voiceState
        updateAudioPowerSubscription(isListening: voiceState == .listening)

        // Mutate the shared model regardless of which surface is visible —
        // it is cheap, and it means the tab is already correct the instant
        // the card collapses back onto it.
        pillModel.voiceState = voiceState
        pillModel.themeColor = companionManager.themeColor
        pillModel.isOutlineEnabled = companionManager.isNotchOutlineEnabled
        pillModel.isAgentActive = companionManager.isForegroundAgentActive
        pillModel.isSilentModeEnabled = companionManager.isSilentModeEnabled
        pillModel.reducesMotion = prefersReducedMotion
        pillModel.activity = companionManager.activeNotchActivity
        pillModel.state = companionManager.state
        pillModel.heyMate = companionManager.hasCompletedOnboarding ? companionManager.heyMate : nil
        pillModel.showsFace = companionManager.hasCompletedOnboarding

        guard !isExpanded, !isTransitioning else { return }
        syncPillFrameToModel()
    }

    /// Resize the tab window to match whatever the model says it needs to
    /// show. One widened size, one dormant size — see
    /// `NotchLayoutMath.activeWidthBonus`.
    private func syncPillFrameToModel() {
        // Provider updates must not cancel the shared animator while it is
        // growing or closing the workspace, or resize a hidden pill.
        guard !isExpanded, !isTransitioning else { return }
        guard let pillPanel, let screen = pillPanel.screen else { return }

        pillModel.occludedTopInset = notchHousing(for: screen)?.inset ?? 0
        pillModel.hardwareNotchWidth = hardwareNotchWidthForCurrentScreen()

        guard let targetFrame = pillFrame(
            for: screen,
            activeInteraction: pillModel.wantsWidenedFrame
        ) else { return }

        guard !framesAreEffectivelyEqual(pillPanel.frame, targetFrame),
              !frameAnimator.isAnimating(panel: pillPanel, to: targetFrame) else { return }
        animateFrame(
            of: pillPanel,
            to: targetFrame,
            duration: NotchLayoutMath.pillResizeDuration
        )
    }

    private func showIfPossible() {
        guard Self.isEnabled else {
            dismissEverything()
            removeStatusItem()
            return
        }

        guard let targetScreen = targetScreen(),
              let pillWindowFrame = pillFrame(for: targetScreen, activeInteraction: pillModel.wantsWidenedFrame) else {
            return
        }

        // No notch and the user chose the menu bar: the status item is the
        // only always-visible surface; the card still opens below the bar.
        if notchHousing(for: targetScreen) == nil {
            installStatusItemIfNeeded()
            pillPanel?.orderOut(nil)
            if !isExpanded { expandedPanel?.orderOut(nil) }
            return
        }
        removeStatusItem()

        if pillPanel == nil {
            pillPanel = makePillPanel()
        }
        guard let pillPanel else { return }

        logDetectedNotch(on: targetScreen, frame: pillWindowFrame)
        pillPanel.setFrame(pillWindowFrame, display: false)
        pillPanel.contentView = makePillContentView(occludedTopInset: notchHousing(for: targetScreen)?.inset ?? 0)

        if isExpanded {
            // Defensive: every normal path collapses before re-placing, but
            // if the card is somehow still flagged open, re-place it at the
            // fresh geometry rather than flashing the tab.
            if isFloatingWorkspace {
                layoutFloatingHome(on: targetScreen)
                pillPanel.orderFrontRegardless()
                return
            }
            if let companionManager, let cardFrame = frame(for: presentedSurface, screen: targetScreen) {
                if expandedPanel == nil {
                    expandedPanel = makeExpandedPanel()
                }
                expandedPanel?.setFrame(cardFrame, display: false)
                expandedPanel?.contentView = makeExpandedContentView(
                    surface: presentedSurface,
                    companionManager: companionManager,
                    occludedTopInset: notchHousing(for: targetScreen)?.inset ?? 0,
                    layoutSize: cardFrame.size
                )
                expandedPanel?.orderFrontRegardless()
            }
            pillPanel.orderOut(nil)
        } else {
            pillPanel.orderFrontRegardless()
            // Put the identical collapsed pixels in front before removing
            // the morph panel. Reverse ordering can expose one compositor
            // frame between windows and makes the notch appear to blink.
            expandedPanel?.orderOut(nil)
        }
    }

    /// The cutout the tab and card are built around: `inset` is its height
    /// and the two x values bound it. Real hardware wins; on a display with
    /// no camera housing, "fake notch" placement synthesizes one flush with
    /// the top edge, centered, as tall as the menu bar. Nil in menu-bar
    /// placement, where the layout math falls back to a card under the bar.
    private struct NotchHousing {
        let inset: CGFloat
        let leftMaxX: CGFloat
        let rightMinX: CGFloat
    }

    private func notchHousing(for screen: NSScreen) -> NotchHousing? {
        let safeInset = screen.safeAreaInsets.top
        if NotchLayoutMath.screenHasNotch(topSafeAreaInset: safeInset),
           let auxTopLeft = screen.auxiliaryTopLeftArea,
           let auxTopRight = screen.auxiliaryTopRightArea {
            return NotchHousing(
                inset: safeInset,
                leftMaxX: auxTopLeft.maxX,
                rightMinX: auxTopRight.minX
            )
        }
        guard AppPresencePreferences.shared.noNotchPlacement == .fakeNotch else { return nil }
        let halfWidth = NotchLayoutMath.fallbackIdleWidth / 2
        return NotchHousing(
            inset: NotchLayoutMath.menuBarHeight(
                screenFrame: screen.frame,
                visibleFrame: screen.visibleFrame,
                systemThickness: NSStatusBar.system.thickness
            ),
            leftMaxX: screen.frame.midX - halfWidth,
            rightMinX: screen.frame.midX + halfWidth
        )
    }

    private func installStatusItemIfNeeded() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let icon = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "HeyMate")
            icon?.isTemplate = true
            button.image = icon
            button.target = self
            button.action = #selector(statusItemClicked)
            button.toolTip = "HeyMate"
        }
        statusItem = item
    }

    private func removeStatusItem() {
        guard let statusItem else { return }
        NSStatusBar.system.removeStatusItem(statusItem)
        self.statusItem = nil
    }

    @objc private func statusItemClicked() {
        handlePillClick()
    }

    /// The display the cursor is on, when it can host the notch (a hardware
    /// notch, or a fake one by preference). Otherwise prefer the built-in
    /// notched display. If this Mac has no camera housing (Studio Display,
    /// iMac, lid-closed laptop on an external), fall back to the main screen
    /// so the control surface still exists without a menu bar.
    private func targetScreen() -> NSScreen? {
        if NSScreen.screens.count > 1,
           let followed = NSScreen.screens.first(where: { Self.displayID(of: $0) == followedDisplayID }),
           notchHousing(for: followed) != nil {
            return followed
        }
        if let builtinScreen = findBuiltinScreen(),
           NotchLayoutMath.screenHasNotch(topSafeAreaInset: builtinScreen.safeAreaInsets.top) {
            return builtinScreen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    /// Re-place the collapsed notch when the cursor crosses onto another
    /// display. Mouse-moved global monitors need no extra permission.
    private func startFollowingCursorDisplay() {
        guard cursorDisplayMonitor == nil else { return }
        cursorDisplayMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, cursorDisplayMonitor != nil else { return }
                followCursorDisplayIfNeeded()
            }
        }
    }

    private func followCursorDisplayIfNeeded() {
        guard !isExpanded, !isTransitioning, rememberCursorDisplay() else { return }
        showIfPossible()
    }

    @discardableResult
    private func rememberCursorDisplay() -> Bool {
        // Keep the last eligible display when the pointer crosses one that
        // cannot host the pill.
        guard NSScreen.screens.count > 1, let screen = Self.screenUnderCursor(),
              let displayID = Self.displayID(of: screen), displayID != followedDisplayID,
              notchHousing(for: screen) != nil else { return false }
        followedDisplayID = displayID
        return true
    }

    private static func screenUnderCursor() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }

    private static func displayID(of screen: NSScreen?) -> CGDirectDisplayID? {
        screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// The built-in display is the only one with a hardware notch. macOS
    /// NSScreen has no isBuiltIn flag — query CoreGraphics with the display ID.
    private func findBuiltinScreen() -> NSScreen? {
        NSScreen.screens.first(where: { screen in
            guard let displayID = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? CGDirectDisplayID else { return false }
            return CGDisplayIsBuiltin(displayID) != 0
        })
    }

    private static var didLogHardwareNotch = false

    /// One-shot log of the live cutout so we can confirm this Mac's
    /// NSScreen geometry (never a hardcoded model table) is driving layout.
    private func logDetectedNotch(on screen: NSScreen, frame: CGRect) {
        guard !Self.didLogHardwareNotch else { return }
        Self.didLogHardwareNotch = true
        NSLog(
            "HeyMate notch: %.0f×%.0f pt at (%.0f, %.0f) on %@ @%.0fx — idle tab matches hardware, no peek",
            Double(frame.width),
            Double(frame.height),
            Double(frame.minX),
            Double(frame.minY),
            Self.hardwareModelIdentifier() as NSString,
            Double(screen.backingScaleFactor)
        )
    }

    private static func hardwareModelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model)
    }

    /// Screen-derived tab frame. Hardware notch when available; otherwise the
    /// software-notch fallback parked just below the menu bar.
    private func pillFrame(for screen: NSScreen, activeInteraction _: Bool) -> CGRect? {
        let outlineEnabled = companionManager?.isNotchOutlineEnabled ?? true
        let housing = notchHousing(for: screen)
        if let housing,
           let hardwareFrame = NotchLayoutMath.pillFrame(
            screenFrame: screen.frame,
            topSafeAreaInset: housing.inset,
            auxiliaryTopLeftMaxX: housing.leftMaxX,
            auxiliaryTopRightMinX: housing.rightMinX,
            activeInteraction: false
           ) {
            return NotchLayoutMath.outlinePaddedFrame(
                hardware: pixelAlign(NotchLayoutMath.compactSurfaceFrame(
                    hardware: NotchLayoutMath.shelfDropFrame(below: hardwareFrame),
                    showsStatus: pillModel.showsStatusText,
                    usageProviderCount: pillModel.showsStatusText ? 0 : pillModel.usageProviderCount,
                    voiceOnly: pillModel.voiceState != .idle,
                    speaking: pillModel.voiceState == .responding && !pillModel.showsFace,
                    hasTodaySuggestions: pillModel.todaySuggestionCount > 0,
                    showsFace: pillModel.showsFace
                ), on: screen),
                isOutlineEnabled: outlineEnabled
            )
        }
        return NotchLayoutMath.outlinePaddedFrame(
            hardware: pixelAlign(
                NotchLayoutMath.compactSurfaceFrame(
                    hardware: NotchLayoutMath.fallbackPillFrame(screenFrame: screen.frame),
                    showsStatus: pillModel.showsStatusText,
                    usageProviderCount: pillModel.showsStatusText ? 0 : pillModel.usageProviderCount,
                    voiceOnly: pillModel.voiceState != .idle,
                    speaking: pillModel.voiceState == .responding && !pillModel.showsFace,
                    hasTodaySuggestions: pillModel.todaySuggestionCount > 0,
                    showsFace: pillModel.showsFace
                ),
                on: screen
            ),
            isOutlineEnabled: outlineEnabled
        )
    }

    private func applyHomeResize(edge: NotchHomeEdge, translation: CGSize) {
        if presentedSurface == .fullChat {
            let baseline = resizeBaseline ?? chatSize
            chatSize = baseline.unclampedApplying(edge: edge, translation: translation).clampedForChat()
        } else {
            let baseline = resizeBaseline ?? homeSize
            homeSize = baseline.applying(edge: edge, translation: translation)
        }
        applyHomeFrame()
    }

    private func finishHomeResize(reset: Bool) {
        if presentedSurface == .fullChat {
            if reset { chatSize = NotchHomeSize.Chat.standard }
            chatSize.saveChat()
        } else {
            if reset { homeSize = .standard }
            homeSize.save()
        }
        resizeBaseline = nil
        applyHomeFrame()
    }

    /// The page the full chat opens on. Read when its surface is built.
    private var fullChatSection: DesktopSection = .chat

    var isFullChatVisible: Bool {
        presentedSurface == .fullChat && expandedPanel?.isVisible == true
    }

    /// Today's suggestions dealt out, as "See all" asks.
    func openTodaySpread() {
        homeContent = .deck
        presentSurface(.fullCard, pinned: true, takesKey: true)
    }

    /// The dealt ideas were stacked again: back to the notch they came from.
    private func returnToIdeasPage() {
        guard isExpanded, isFloatingWorkspace, installedHomeContent == .deck else { return }
        homeContent = .talk
        homeState.page = .ideas
        presentSurface(.fullCard, pinned: true, takesKey: true)
    }

    /// The day thread is open, in the notch or in its own window, with
    /// anything that needs the person right beside it.
    private var isChatShowingWork: Bool {
        guard let companionManager else { return false }
        return companionManager.isDayThreadInFront || (isFullChatVisible && companionManager.usesDayThread)
    }

    /// The open notch is showing HeyMate itself, so a turn plays out there.
    var isTalkHomeOpen: Bool {
        isExpanded && isFloatingWorkspace && installedHomeContent == .talk && expandedPanel?.isVisible == true
    }

    /// True while the floating home or the notch card is open.
    var isHomeOpen: Bool { isExpanded && expandedPanel?.isVisible == true }

    func closeFullChat() {
        guard presentedSurface == .fullChat else { return }
        collapseAndUnpin()
    }

    /// The workspace, grown out of the notch, on `section`. Pinned and
    /// focused, so the composer takes typing straight away.
    func openFullChat(section: DesktopSection = .chat) {
        companionManager?.activateConnectorsIfNeeded()
        fullChatSection = section
        if isExpanded, presentedSurface == .fullChat, expandedPanel?.isVisible == true {
            NotificationCenter.default.post(
                name: .heyMateDesktopSelectSection,
                object: nil,
                userInfo: ["section": section.rawValue]
            )
        }
        presentSurface(.fullChat, pinned: true)
    }

    /// Never taller or wider than the screen it hangs on.
    private func fittedChatSize(on screen: NSScreen) -> NotchHomeSize {
        let inset = notchHousing(for: screen)?.inset ?? NotchLayoutMath.fallbackMenuBarHeight
        return NotchHomeSize(
            width: min(chatSize.width, screen.frame.width - 24),
            heightBelowHousing: min(chatSize.heightBelowHousing, screen.frame.height - inset - 24)
        )
    }

    private func applyHomeFrame() {
        guard isExpanded, let screen = currentTargetScreen(),
              let nextFrame = frame(for: presentedSurface, screen: screen) else { return }
        expandedPanel?.setFrame(nextFrame, display: true, animate: false)
        surfaceTransitionModel.resizedLayoutSize = nextFrame.size
    }

    private func currentTargetScreen() -> NSScreen? {
        expandedPanel?.screen ?? pillPanel?.screen ?? NSScreen.main
    }

    /// Screen-derived frame for the requested expanded surface.
    private func frame(for surface: NotchPresentedSurface, screen: NSScreen) -> CGRect? {
        switch surface {
        case .fullCard:
            return expandedCardFrame(for: screen, size: homeSize)
        case .fullChat:
            return expandedCardFrame(for: screen, size: fittedChatSize(on: screen))
        case .compactChat:
            return compactChatFrame(for: screen)
        case .connectorSuggestion:
            return connectorSuggestionFrame(for: screen)
        case .caption:
            return captionFrame(for: screen)
        }
    }

    /// Sized to the caption's text, so a short reply is a slim strip.
    private func captionFrame(for screen: NSScreen) -> CGRect? {
        let height = NotchLayoutMath.captionHeight(
            textHeight: captionTextHeight(CaptionText.display(companionManager?.cursorCaptionText ?? "")),
            hasProgress: companionManager?.captionLead != nil,
            hasReel: companionManager?.cursorCaptionReel != nil
        )
        if let housing = notchHousing(for: screen),
           let hardwareFrame = NotchLayoutMath.compactChatFrame(
            screenFrame: screen.frame,
            topSafeAreaInset: housing.inset,
            auxiliaryTopLeftMaxX: housing.leftMaxX,
            auxiliaryTopRightMinX: housing.rightMinX,
            contentWidth: NotchLayoutMath.captionWidth,
            contentHeight: height
           ) {
            return pixelAlign(hardwareFrame, on: screen)
        }
        return pixelAlign(
            NotchLayoutMath.fallbackCompactChatFrame(
                screenFrame: screen.frame,
                contentWidth: NotchLayoutMath.captionWidth,
                contentHeight: height
            ),
            on: screen
        )
    }

    /// Screen-derived expanded-card frame — hardware notch when available,
    /// software-notch fallback otherwise. Always returns a frame once a
    /// target screen exists, so the control surface cannot go missing.
    private func expandedCardFrame(for screen: NSScreen, size: NotchHomeSize) -> CGRect? {
        let housing = notchHousing(for: screen)
        if let housing,
           let hardwareFrame = NotchLayoutMath.expandedFrame(
            screenFrame: screen.frame,
            topSafeAreaInset: housing.inset,
            auxiliaryTopLeftMaxX: housing.leftMaxX,
            auxiliaryTopRightMinX: housing.rightMinX,
            contentWidth: size.width,
            contentHeight: size.heightBelowHousing
           ) {
            return pixelAlign(hardwareFrame, on: screen)
        }
        return pixelAlign(
            NotchLayoutMath.fallbackExpandedFrame(
                screenFrame: screen.frame,
                contentWidth: size.width,
                contentHeight: size.heightBelowHousing
            ),
            on: screen
        )
    }

    private func compactChatFrame(for screen: NSScreen) -> CGRect? {
        let housing = notchHousing(for: screen)
        let compactSize = homeSize.atLeast(.compactChatMinimum)
        if let housing,
           let hardwareFrame = NotchLayoutMath.compactChatFrame(
            screenFrame: screen.frame,
            topSafeAreaInset: housing.inset,
            auxiliaryTopLeftMaxX: housing.leftMaxX,
            auxiliaryTopRightMinX: housing.rightMinX,
            contentWidth: compactSize.width,
            contentHeight: compactSize.heightBelowHousing
           ) {
            return pixelAlign(hardwareFrame, on: screen)
        }
        return pixelAlign(
            NotchLayoutMath.fallbackCompactChatFrame(
                screenFrame: screen.frame,
                contentWidth: compactSize.width,
                contentHeight: compactSize.heightBelowHousing
            ),
            on: screen
        )
    }

    private func connectorSuggestionFrame(for screen: NSScreen) -> CGRect? {
        let housing = notchHousing(for: screen)
        if let housing,
           let hardwareFrame = NotchLayoutMath.connectorSuggestionFrame(
            screenFrame: screen.frame,
            topSafeAreaInset: housing.inset,
            auxiliaryTopLeftMaxX: housing.leftMaxX,
            auxiliaryTopRightMinX: housing.rightMinX
           ) {
            return pixelAlign(hardwareFrame, on: screen)
        }
        return pixelAlign(
            NotchLayoutMath.fallbackConnectorSuggestionFrame(screenFrame: screen.frame),
            on: screen
        )
    }

    private func hardwareNotchWidthForCurrentScreen() -> CGFloat {
        guard let screen = targetScreen() else {
            return NotchLayoutMath.fallbackIdleWidth
        }
        if let housing = notchHousing(for: screen),
           let hardwareFrame = NotchLayoutMath.pillFrame(
            screenFrame: screen.frame,
            topSafeAreaInset: housing.inset,
            auxiliaryTopLeftMaxX: housing.leftMaxX,
            auxiliaryTopRightMinX: housing.rightMinX
           ) {
            return pixelAlign(hardwareFrame, on: screen).width
        }
        return NotchLayoutMath.fallbackIdleWidth
    }

    /// Snap a global point-space rect onto this screen's backing pixels so
    /// a 1.5pt halo lands on whole physical pixels instead of half-pixels.
    private func pixelAlign(_ rect: CGRect, on screen: NSScreen) -> CGRect {
        NotchLayoutMath.backingAlignedRect(rect, scale: screen.backingScaleFactor)
    }

    private func makePillPanel() -> NSPanel {
        let panel = NotchFileDropPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above both the menu bar (.mainMenu) and status items (.statusBar) —
        // lower levels get covered by / conformed out of the menu-bar strip
        // that surrounds the physical notch.
        panel.level = .mainMenu + 3
        // The bezel around the camera housing is always black regardless of
        // system theme — force dark so the tab's black matches it exactly.
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        // Must now RECEIVE events: hover drives the delayed expand and clicks
        // toggle the pinned card. Non-activating keeps keyboard focus with
        // whatever app the user is working in.
        panel.ignoresMouseEvents = false
        panel.isMovable = false
        panel.worksWhenModal = true
        panel.onDropFiles = { [weak self] urls in
            guard let companionManager = self?.companionManager, companionManager.hasCompletedOnboarding else { return false }
            // The notch no longer keeps a shelf: HeyMate swallows the file
            // and asks whether to chat about it or share it.
            return companionManager.fileDropMouth.swallow(urls, near: NSEvent.mouseLocation)
        }
        panel.onFileDragHover = { [weak self] targeted in
            guard let self, pillModel.isFileDragTargeted != targeted else { return }
            if targeted { cancelPendingHoverExpand() }
            pillModel.isFileDragTargeted = targeted
        }
        panel.registerForDraggedTypes([.fileURL])
        AppPresencePreferences.shared.registerAmbientWindow(panel)
        return panel
    }

    private func makeExpandedPanel() -> NSPanel {
        let panel = KeyableNotchPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Same level as the tab: both surfaces must sit above the menu-bar
        // strip, and the card replaces the tab rather than stacking with it.
        panel.level = .mainMenu + 3
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        // The card hosts real controls (tabs, buttons, scroll); it must take
        // mouse events but still never steal keyboard focus.
        panel.ignoresMouseEvents = false
        panel.isMovable = false
        panel.worksWhenModal = true
        AppPresencePreferences.shared.registerAmbientWindow(panel)
        return panel
    }

    // MARK: Content construction

    /// Built exactly once per panel. The model reference inside is stable,
    /// so nothing here ever needs to be re-created for a state change.
    private func makePillContentView(occludedTopInset: CGFloat) -> NotchInteractionHostingView {
        pillModel.occludedTopInset = occludedTopInset
        pillModel.hardwareNotchWidth = hardwareNotchWidthForCurrentScreen()
        if let companionManager {
            pillModel.voiceState = companionManager.voiceState
            pillModel.themeColor = companionManager.themeColor
            pillModel.isOutlineEnabled = companionManager.isNotchOutlineEnabled
            pillModel.isAgentActive = companionManager.isForegroundAgentActive
            pillModel.isSilentModeEnabled = companionManager.isSilentModeEnabled
            pillModel.reducesMotion = prefersReducedMotion
            syncAgentStatus(companionManager.agentRuns.map(NotchCompactStatus.Snapshot.init(run:)))
            pillModel.activity = companionManager.activeNotchActivity
            pillModel.state = companionManager.state
            pillModel.heyMate = companionManager.hasCompletedOnboarding ? companionManager.heyMate : nil
            pillModel.showsFace = companionManager.hasCompletedOnboarding
        }

        let hostingView = NotchInteractionHostingView(
            rootView: AnyView(NotchPillView(model: pillModel).alwaysDarkSurface())
        )
        hostingView.clipsToBounds = true
        hostingView.onMouseEnter = { [weak self] in self?.handlePillMouseEnter() }
        hostingView.onMouseExit = { [weak self] in self?.handlePillMouseExit() }
        hostingView.onClick = { [weak self] in self?.handlePillClick() }
        hostingView.setAccessibilityElement(true)
        hostingView.setAccessibilityRole(.button)
        hostingView.setAccessibilityLabel("HeyMate notch")
        hostingView.setAccessibilityHelp("Opens HeyMate. Drop files below the camera to add them to the shelf.")
        return hostingView
    }

    private func makeExpandedContentView(
        surface: NotchPresentedSurface,
        companionManager: CompanionManager,
        occludedTopInset: CGFloat,
        layoutSize: CGSize
    ) -> NotchInteractionHostingView {
        let rootView = makeSurfaceRootView(
            surface: surface,
            companionManager: companionManager,
            occludedTopInset: occludedTopInset,
            layoutSize: layoutSize
        )
        let hostingView = NotchInteractionHostingView(rootView: AnyView(rootView.alwaysDarkSurface()))
        hostingView.clipsToBounds = true
        hostingView.sizingOptions = []
        hostingView.onMouseEnter = { [weak self] in self?.handleExpandedCardMouseEnter() }
        hostingView.onMouseExit = { [weak self] in self?.handleExpandedCardMouseExit() }
        hostingView.onClick = { [weak self] in self?.pinExpandedCardAndTakeKey() }
        return hostingView
    }

    private func makeSurfaceRootView(
        surface: NotchPresentedSurface,
        companionManager: CompanionManager,
        occludedTopInset: CGFloat,
        layoutSize: CGSize
    ) -> NotchSurfaceRoot {
        NotchSurfaceRoot(
            surface: surface,
            companionManager: companionManager,
            occludedTopInset: occludedTopInset,
            layoutSize: layoutSize,
            hardwareNotchWidth: hardwareNotchWidthForCurrentScreen(),
            fullChatSection: fullChatSection,
            transitionModel: surfaceTransitionModel,
            onClose: { [weak self] in self?.collapseAndUnpin() },
            onResizeBegan: { [weak self] in
                guard let self else { return }
                resizeBaseline = presentedSurface == .fullChat ? chatSize : homeSize
                // A fast drag leaves the card; resizing must not read as
                // the pointer moving away.
                cancelPendingGraceCollapse()
                isPinned = true
            },
            onResizeChanged: { [weak self] edge, translation in
                self?.applyHomeResize(edge: edge, translation: translation)
            },
            onResizeEnded: { [weak self] reset in self?.finishHomeResize(reset: reset) }
        )
    }

    private func presentFloatingHome(on screen: NSScreen, companionManager: CompanionManager, takesKey: Bool, startsOnAsk: Bool) {
        let panel = expandedPanel ?? makeExpandedPanel()
        expandedPanel = panel
        homeSpread = false
        installedHomeContent = homeContent
        // Going between the notch and the dealt ideas swaps in place.
        let isSwap = floatingHomeBackdrop != nil
        if !isSwap { showFloatingBackdrop(on: screen) }
        switch homeContent {
        case .talk:
            installTalkHome(in: panel, on: screen, companionManager: companionManager, startsOnAsk: startsOnAsk)
        case .deck:
            homeSpread = true
            installIdeasDeck(in: panel, on: screen, companionManager: companionManager)
        }
        layoutFloatingHome(on: screen, opening: !isSwap)
        if notchHousing(for: screen) != nil { pillPanel?.orderFrontRegardless() }
        if takesKey { panel.makeKeyAndOrderFront(nil) }
    }

    private func showFloatingBackdrop(on screen: NSScreen) {
        let backdrop = OverlayWindow(screen: screen)
        // The workspace owns its motion, including the static Reduce Motion path.
        backdrop.animationBehavior = .none
        backdrop.level = .mainMenu + 1
        backdrop.title = "HeyMate Focus"
        backdrop.collectionBehavior.insert(.ignoresCycle)
        let host = NSHostingView(rootView: NotchFocusBackdrop())
        host.sizingOptions = []
        backdrop.contentView = host
        AppPresencePreferences.shared.registerAmbientWindow(backdrop)
        floatingHomeBackdrop = backdrop
        backdrop.alphaValue = prefersReducedMotion ? 1 : 0
        backdrop.orderFrontRegardless()
    }

    private func installTalkHome(in panel: NSPanel, on screen: NSScreen, companionManager: CompanionManager, startsOnAsk: Bool) {
        panel.animationBehavior = .none
        panel.title = "HeyMate"
        panel.hasShadow = false
        panel.acceptsMouseMovedEvents = true
        isPointerOnTalkHome = false
        talkContentHeight = 420
        let host = NotchInteractionHostingView(rootView: AnyView(
            NotchTalkHome(
                companionManager: companionManager,
                state: homeState,
                topInset: notchHousing(for: screen)?.inset ?? 0,
                notesBeside: NotchTalkLayout.notesFitBeside(screenWidth: screen.visibleFrame.width),
                maximumHeight: screen.visibleFrame.height - NotchHomeLayout.gap,
                startsOnAsk: startsOnAsk,
                onClose: { [weak self] in self?.collapseAndUnpin() },
                onPointerInside: { [weak self] inside in self?.talkPointerMoved(inside: inside) },
                onContentHeight: { [weak self] height in self?.fitTalkHome(to: height) },
                onSpreadIdeas: { [weak self] in
                    // After the click's own update: this swaps its view out.
                    Task { @MainActor in self?.openTodaySpread() }
                })
            .alwaysDarkSurface()
        ))
        host.sizingOptions = []
        host.onClick = { [weak self, weak panel] in
            guard let self else { return }
            // The window is wider than what is drawn. A click on nothing puts
            // the notch away, like a click anywhere else on the screen.
            guard isPointerOnHome(NSEvent.mouseLocation) else {
                collapseAndUnpin()
                return
            }
            isPinned = true
            cancelPendingGraceCollapse()
            panel?.makeKey()
        }
        panel.contentView = host
    }

    private func talkPointerMoved(inside: Bool) {
        guard isPointerOnTalkHome != inside else { return }
        isPointerOnTalkHome = inside
        if inside { handleExpandedCardMouseEnter() } else { handleExpandedCardMouseExit() }
    }

    /// Where the drawing ends, for clicks and hovering. The window itself is
    /// already as tall as it can be: resizing it under a moving panel threw
    /// everything down by the difference for a frame.
    private func fitTalkHome(to height: CGFloat) {
        guard height > 1 else { return }
        talkContentHeight = height
    }

    private func installIdeasDeck(in panel: NSPanel, on screen: NSScreen, companionManager: CompanionManager) {
        panel.animationBehavior = .none
        panel.title = "HeyMate Home"
        panel.hasShadow = false
        panel.acceptsMouseMovedEvents = true
        homeSizing.size = homeFrame(on: screen, spread: true).size
        let host = NotchInteractionHostingView(rootView: AnyView(
            NotchIdeasDeck(
                companionManager: companionManager,
                sizing: homeSizing,
                topInset: notchHousing(for: screen)?.inset ?? 0,
                onClose: { [weak self] in self?.collapseAndUnpin() },
                onStacked: { [weak self] in Task { @MainActor in self?.returnToIdeasPage() } })
            .alwaysDarkSurface()
        ))
        host.sizingOptions = []
        host.onMouseEnter = { [weak self] in self?.handleExpandedCardMouseEnter() }
        host.onMouseExit = { [weak self] in self?.handleExpandedCardMouseExit() }
        host.onClick = { [weak self, weak panel] in
            self?.isPinned = true
            self?.cancelPendingGraceCollapse()
            panel?.makeKey()
        }
        panel.contentView = host
    }

    private func workspaceAnchor(on screen: NSScreen) -> CGRect {
        if let housing = notchHousing(for: screen),
           let frame = NotchLayoutMath.pillFrame(
               screenFrame: screen.frame, topSafeAreaInset: housing.inset,
               auxiliaryTopLeftMaxX: housing.leftMaxX, auxiliaryTopRightMinX: housing.rightMinX,
               activeInteraction: false
           ) {
            return pixelAlign(frame, on: screen)
        }
        return NotchLayoutMath.fallbackPillFrame(screenFrame: screen.frame)
    }

    private func homeFrame(on screen: NSScreen, spread: Bool) -> CGRect {
        if installedHomeContent == .talk {
            let docked = notchHousing(for: screen) != nil
            return pixelAlign(NotchTalkLayout.frame(
                notchMidX: workspaceAnchor(on: screen).midX,
                top: docked ? screen.frame.maxY : screen.visibleFrame.maxY - NotchHomeLayout.floatingDrop,
                visible: screen.visibleFrame,
                height: talkWindowHasAllRoom ? .greatestFiniteMagnitude : talkContentHeight,
                besideNotes: NotchTalkLayout.notesFitBeside(screenWidth: screen.visibleFrame.width)), on: screen)
        }
        return pixelAlign(NotchHomeLayout.frame(notch: workspaceAnchor(on: screen), screen: screen.frame,
                                         visible: screen.visibleFrame,
                                         docked: notchHousing(for: screen) != nil, spread: spread), on: screen)
    }

    private func layoutFloatingHome(on screen: NSScreen, opening: Bool = false) {
        guard let expandedPanel else { return }
        floatingHomeAnimator.cancel()
        let animate = !prefersReducedMotion && opening
        talkWindowHasAllRoom = !animate
        let destination = homeFrame(on: screen, spread: homeSpread)
        let anchor = workspaceAnchor(on: screen)
        // Opening grows out of the notch. Spreading and stacking swap the
        // frame at once: the black panel dissolves or returns in SwiftUI while
        // the cards fly, so a full-screen window never sweeps across.
        homeSizing.size = destination.size
        // The home has no panel; a window shadow would outline empty space.
        expandedPanel.hasShadow = false
        guard animate else {
            expandedPanel.alphaValue = 1
            expandedPanel.setFrame(destination, display: true)
            if !expandedPanel.isVisible { expandedPanel.orderFrontRegardless() }
            floatingHomeBackdrop?.alphaValue = 1
            isTransitioning = false
            return
        }
        if opening {
            expandedPanel.alphaValue = 0
            expandedPanel.setFrame(NotchHomeLayout.launchFrame(for: destination, from: anchor), display: true)
        }
        if !expandedPanel.isVisible { expandedPanel.orderFrontRegardless() }
        floatingHomeAnimator.animate(panel: expandedPanel, to: destination, duration: opening ? 0.3 : 0.26,
                                     curve: .swoosh,
            onProgress: { [weak self, weak expandedPanel] _, time in
                guard opening else { return }
                expandedPanel?.alphaValue = min(time / 0.35, 1)
                self?.floatingHomeBackdrop?.alphaValue = min(time / 0.7, 1)
            },
            completion: { [weak self] in
                guard let self else { return }
                isTransitioning = false
                if isTalkHomeOpen, let screen = currentTargetScreen() {
                    talkWindowHasAllRoom = true
                    self.expandedPanel?.setFrame(homeFrame(on: screen, spread: false), display: true)
                }
            })
    }

    private func closeFloatingHome(on screen: NSScreen) {
        guard let expandedPanel else { return }
        let anchor = workspaceAnchor(on: screen)
        let alpha = expandedPanel.alphaValue
        let backdropAlpha = floatingHomeBackdrop?.alphaValue ?? 0
        isTransitioning = true
        if installedHomeContent == .talk, talkWindowHasAllRoom {
            talkWindowHasAllRoom = false
            expandedPanel.setFrame(homeFrame(on: screen, spread: false), display: true)
        }
        floatingHomeAnimator.animate(panel: expandedPanel,
            to: NotchHomeLayout.launchFrame(for: expandedPanel.frame, from: anchor),
            duration: 0.20, curve: .easeInCubic,
            onProgress: { [weak self, weak expandedPanel] progress, time in
                expandedPanel?.alphaValue = alpha * (1 - progress)
                self?.floatingHomeBackdrop?.alphaValue = backdropAlpha * (1 - time)
            },
            completion: { [weak self] in
                self?.hideFloatingHome()
                self?.finishCollapse()
            })
    }

    private func hideFloatingHome(keepsBackdrop: Bool = false) {
        floatingHomeAnimator.cancel()
        homeSpread = false
        isPointerOnTalkHome = false
        if installedHomeContent != nil {
            installedHomeContent = nil
            // Ordering out a reused window can leave SwiftUI tasks alive.
            expandedPanel?.contentView = nil
        }
        if !keepsBackdrop {
            floatingHomeBackdrop?.orderOut(nil)
            floatingHomeBackdrop = nil
        }
        // The main card is reused for chat and attached surfaces.
        if let expandedPanel, expandedPanel.alphaValue < 1 {
            expandedPanel.orderOut(nil)
            expandedPanel.alphaValue = 1
        }
    }

    private func handleApprovalChanged(isPending: Bool) {
        if isPending {
            expandPinned()
        } else if isExpanded, presentedSurface == .fullCard, !isFloatingWorkspace,
                  let companionManager, companionManager.hasCompletedOnboarding,
                  companionManager.computerUseCoordinator.pendingRequest == nil {
            presentSurface(.fullCard, pinned: isPinned, takesKey: expandedPanel?.isKeyWindow == true)
        }
    }

    // MARK: Expand / collapse state machine

    /// Hover widens the tab, lights its peek slots, then opens the card when
    /// open-on-hover is enabled (the default for new installs).
    private func handlePillMouseEnter() {
        cancelPendingGraceCollapse()
        guard !isExpanded, !isTransitioning else { return }
        isPillHovered = true
        pillModel.isHovered = true
        syncPillFrameToModel()
        if Self.hoverOpensCard && NSEvent.pressedMouseButtons == 0 {
            scheduleHoverExpand()
        }
    }

    private func handlePillMouseExit() {
        cancelPendingHoverExpand()
        guard !isExpanded else {
            if isFloatingWorkspace, !isPinned { scheduleGraceCollapse() }
            return
        }
        isPillHovered = false
        pillModel.isHovered = false
        syncPillFrameToModel()
    }

    /// Browser context may surface a connector without user interaction.
    /// Keep it persistent enough to reach, but never take keyboard focus
    /// from the browser that produced the suggestion.
    private func handleConnectorSuggestionChange(_ suggestion: ContextualConnectorSuggestion?) {
        guard let companionManager else { return }
        hasDeferredConnectionSuggestion = false

        guard let suggestion else {
            if isExpanded, presentedSurface == .connectorSuggestion {
                collapseAndUnpin()
            }
            return
        }

        let monitor = companionManager.contextualConnectorSuggestionMonitor
        let isConfirmation = monitor.connectionConfirmation == suggestion
        guard Self.isEnabled else {
            if isConfirmation { monitor.dismissConnectionConfirmation() }
            return
        }
        guard isConfirmation || !companionManager.composioConnections.state(for: suggestion.toolkitSlug).isConnected else { return }
        if isExpanded && presentedSurface == .connectorSuggestion { return }
        if isExpanded || isTransitioning || companionManager.isAttachedDesktopPanelVisible {
            hasDeferredConnectionSuggestion = true
            return
        }

        presentSurface(.connectorSuggestion, pinned: true, takesKey: false)
    }

    private func handlePillClick() {
        if focusPassiveConnectionSuggestion() { return }
        if isExpanded {
            collapseAndUnpin()
        } else {
            HeyMateAnalytics.track(.notchOpened)
            guard pendingClickOpenTask == nil else { return }
            cancelPendingHoverExpand()
            if prefersReducedMotion {
                presentSurface(.fullCard, pinned: true)
                return
            }
            let cue = NotchOpenCue(kind: .click, duration: NotchLayoutMath.clickPreparationDuration)
            pillModel.openingCue = cue
            pillModel.reducesMotion = prefersReducedMotion
            pendingClickOpenTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(cue.duration))
                guard !Task.isCancelled, let self, self.pillModel.openingCue?.id == cue.id else { return }
                self.pendingClickOpenTask = nil
                self.presentSurface(.fullCard, pinned: true)
            }
        }
    }

    private func handleExpandedCardMouseEnter() {
        // Caught mid-fold: reopen from the current frame and morph state.
        // Deferred one turn: presenting swaps this hosting view out, which
        // must not happen inside its own mouseEntered.
        if catchableCollapseSurface != nil, !isExpanded, isTransitioning {
            Task { @MainActor [weak self] in
                guard let self, let surface = self.catchableCollapseSurface,
                      !self.isExpanded, self.isTransitioning,
                      self.expandedPanel?.isVisible == true else { return }
                self.catchableCollapseSurface = nil
                self.presentSurface(surface, pinned: false)
            }
            return
        }
        // Re-entering within the grace window cancels the scheduled collapse
        // — this is what makes the grace feel forgiving instead of laggy.
        cancelPendingGraceCollapse()
        if presentedSurface == .caption {
            companionManager?.isCursorCaptionHeld = true
        }
    }

    private func handleExpandedCardMouseExit() {
        companionManager?.isCursorCaptionHeld = false
        guard isExpanded, !isPinned, !isAboutPopoverPresented else { return }
        scheduleGraceCollapse()
    }

    /// Hover delay elapsed → drop the card open but unpinned, so leaving it
    /// auto-collapses again.
    private func expandAfterHover() {
        guard !isExpanded, !isTransitioning else { return }
        // The attached panel's neck sits over the notch, so crossing it
        // must not pop the card on top of the panel.
        if companionManager?.isAttachedDesktopPanelVisible == true { return }
        // Deliberately does NOT kick off connector restore. A hover is often
        // just a cursor crossing the notch on its way somewhere else, and a
        // password panel is far too heavy an answer to that. Restore waits
        // for an act of intent: opening chat, the window, or speaking.
        presentSurface(.fullCard, pinned: false)
    }

    private func pinExpandedCardAndTakeKey() {
        guard isExpanded else { return }
        if focusPassiveConnectionSuggestion() { return }
        isPinned = true
        cancelPendingGraceCollapse()
        expandedPanel?.makeKey()
    }

    /// Fade the card and pass mouse through so a drag can land on System
    /// Settings instead of dying on the notch window sitting above it.
    private func setPrivacyDragChrome(active: Bool) {
        guard let expandedPanel else { return }
        if active {
            isPinned = true
            cancelPendingGraceCollapse()
            expandedPanelAlphaBeforePrivacyDrag = expandedPanel.alphaValue
            expandedPanel.alphaValue = 0.12
            expandedPanel.ignoresMouseEvents = true
        } else {
            expandedPanel.alphaValue = expandedPanelAlphaBeforePrivacyDrag
            expandedPanel.ignoresMouseEvents = false
        }
    }

    private func presentSurface(
        _ surface: NotchPresentedSurface,
        pinned: Bool,
        takesKey: Bool? = nil
    ) {
        cancelScheduledTransitions()
        catchableCollapseSurface = nil
        // Stop any in-flight pill hover-widen so it doesn't keep ticking
        // frames under/after the card morph — that double animation is what
        // reads as "widens left-right, then finally opens" instead of one
        // continuous liquid glass expand.
        frameAnimator.cancel()
        guard let companionManager else { return }
        // One thing hangs from the notch at a time: opening the card on
        // purpose folds the attached panel.
        companionManager.foldAttachedDesktopPanel()
        guard let targetScreen = targetScreen(),
              let destinationFrame = frame(for: surface, screen: targetScreen) else { return }

        let shouldTakeKey = takesKey ?? pinned
        let opensFloatingWorkspace = surface == .fullCard && companionManager.hasCompletedOnboarding
            && companionManager.computerUseCoordinator.pendingRequest == nil

        // The card home has nowhere to show an app's request.
        if companionManager.connectorToolCoordinator.pendingRequest != nil {
            homeContent = .talk
            homeState.page = .talk
        }
        isPinned = pinned
        isPillHovered = false

        let isAlreadyShowingSameSurface = isExpanded
            && presentedSurface == surface
            && opensFloatingWorkspace == isFloatingWorkspace
            && (!opensFloatingWorkspace || installedHomeContent == homeContent)
            && expandedPanel?.isVisible == true
            && !isTransitioning

        if isAlreadyShowingSameSurface {
            if shouldTakeKey {
                expandedPanel?.makeKey()
            }
            return
        }

        let preservesSurfaceMorph = surface == presentedSurface
            && expandedPanel?.isVisible == true
        if isExpanded, presentedSurface == .connectorSuggestion, surface != .connectorSuggestion {
            companionManager.contextualConnectorSuggestionMonitor.dismissConnectionConfirmation()
        }
        hideFloatingHome(keepsBackdrop: opensFloatingWorkspace)
        homeSpread = false
        isFloatingWorkspace = opensFloatingWorkspace
        presentedSurface = surface
        isExpanded = true
        isTransitioning = true
        // Every open makes a sound; hover-peeks are softer than a deliberate
        // open. The caption is silent: HeyMate's voice is the sound.
        if surface != .caption {
            if pinned {
                HeyMateCue.shared.fire(.panelOpen)
            } else {
                UISoundPlayer.shared.playDisclosure(.peek, isOpen: true)
            }
        }
        installDismissalMonitors()

        if opensFloatingWorkspace {
            let startsOnAsk = companionManager.shouldRevealAgentsTab
            companionManager.shouldRevealAgentsTab = false
            presentFloatingHome(on: targetScreen, companionManager: companionManager, takesKey: shouldTakeKey, startsOnAsk: startsOnAsk)
            return
        }
        if expandedPanel == nil {
            expandedPanel = makeExpandedPanel()
        }
        guard let expandedPanel else { return }
        expandedPanel.animationBehavior = .default
        expandedPanel.hasShadow = false
        expandedPanel.title = ""

        // Grow from wherever the current visible surface actually is. The
        // window's real frame animates from here to `destinationFrame`
        // (`animateFrame`, the same per-frame technique the pill hover-widen
        // already uses) — the content underneath is always full destination
        // size and gets revealed as the window grows, so there is no
        // SwiftUI-level shape morph for GlassEffectContainer to fight with.
        let startFrame: CGRect
        if expandedPanel.isVisible {
            startFrame = expandedPanel.frame
        } else if let pillPanel, pillPanel.isVisible {
            startFrame = pillPanel.frame
        } else {
            startFrame = pillFrame(for: targetScreen, activeInteraction: false) ?? destinationFrame
        }

        surfaceTransitionModel.prepare(preservingMorph: preservesSurfaceMorph)
        expandedPanel.setFrame(startFrame, display: false)
        expandedPanel.contentView = makeExpandedContentView(
            surface: surface,
            companionManager: companionManager,
            occludedTopInset: notchHousing(for: targetScreen)?.inset ?? 0,
            layoutSize: destinationFrame.size
        )
        if shouldTakeKey {
            expandedPanel.makeKeyAndOrderFront(nil)
        } else {
            expandedPanel.orderFrontRegardless()
        }
        // Force the prepared pill-state surface through AppKit before the
        // original pill disappears. Both windows now overlap with identical
        // black pixels for the handoff frame.
        expandedPanel.contentView?.displayIfNeeded()
        pillPanel?.orderOut(nil)

        if prefersReducedMotion {
            expandedPanel.setFrame(destinationFrame, display: true, animate: false)
            surfaceTransitionModel.showWithoutAnimation()
            isTransitioning = false
            if shouldTakeKey { expandedPanel.makeKey() }
            return
        }

        surfaceTransitionModel.present()
        // One spring clock for frame and silhouette. Width stays bounded;
        // only vertical travel receives the restrained settling tail.
        animateFrame(
            of: expandedPanel,
            to: destinationFrame,
            duration: surface == .fullChat ? NotchLayoutMath.workspaceExpandDuration : NotchLayoutMath.expandDuration,
            curve: .surfaceOpen,
            onProgress: { [weak self] easedProgress, linearProgress in
                self?.surfaceTransitionModel.updateMorph(
                    easedProgress: easedProgress,
                    linearProgress: linearProgress,
                    followsFrame: true
                )
            },
            completion: { [weak self] in
                guard let self else { return }
                self.isTransitioning = false
                if shouldTakeKey { self.expandedPanel?.makeKey() }
                // Words that streamed in during the open.
                if surface == .caption { self.syncCaption() }
            }
        )
    }

    /// Every close path funnels here: mouse-exit grace expiry, second tab
    /// click, the card's close button, feature disable, teardown, and
    /// display-geometry changes. Always unpins — an unpinned hover-expand
    /// never needs a separate unpin step, and pinning never survives a
    /// collapse.
    private func collapseAndUnpin(animated: Bool = true, catchable: Bool = false, dismissCaption: Bool = true) {
        cancelScheduledTransitions()
        frameAnimator.cancel()
        catchableCollapseSurface = nil
        let wasPinned = isPinned
        let wasCaption = presentedSurface == .caption
        if isExpanded, presentedSurface == .connectorSuggestion {
            companionManager?.contextualConnectorSuggestionMonitor.dismissConnectionConfirmation()
        }
        if isTalkHomeOpen, wasPinned, let companionManager {
            // Put away on purpose mid-reply: the caption must not drop the
            // same words straight back down.
            isCaptionDismissed = !companionManager.cursorCaptionText.isEmpty
        }
        let wasFloating = isFloatingWorkspace
        isFloatingWorkspace = false
        isPinned = false
        isPillHovered = false
        pillModel.isHovered = false
        if wasCaption, let companionManager {
            companionManager.isCursorCaptionHeld = false
            if dismissCaption { isCaptionDismissed = !companionManager.cursorCaptionText.isEmpty }
        }

        guard isExpanded, let expandedPanel, expandedPanel.isVisible else {
            hideFloatingHome()
            finishCollapse()
            return
        }

        isExpanded = false
        expandedPanel.resignKey()
        homeSpread = false

        if !animated {
            hideFloatingHome()
            finishCollapse()
            return
        }
        if wasFloating {
            if !prefersReducedMotion, let screen = currentTargetScreen() {
                closeFloatingHome(on: screen)
            } else {
                hideFloatingHome()
                finishCollapse()
            }
            return
        }

        isTransitioning = true
        if catchable, !wasPinned, presentedSurface == .fullCard {
            catchableCollapseSurface = presentedSurface
        }
        surfaceTransitionModel.dismiss()
        if !wasCaption {
            if wasPinned {
                HeyMateCue.shared.fire(.panelClose)
            } else {
                UISoundPlayer.shared.playDisclosure(.peek, isOpen: false)
            }
        }

        // Shrink the real window back toward the pill's own frame, same
        // technique as the expand — a real collapse, not a shape morph.
        let collapseTargetFrame = targetScreen()
            .flatMap { pillFrame(for: $0, activeInteraction: pillModel.wantsWidenedFrame) }
            ?? expandedPanel.frame
        let closesWorkspace = presentedSurface == .fullChat
        animateFrame(
            of: expandedPanel,
            to: collapseTargetFrame,
            duration: closesWorkspace ? NotchLayoutMath.workspaceCollapseDuration : NotchLayoutMath.collapseDuration,
            curve: .surfaceClose,
            onProgress: { [weak self] easedProgress, linearProgress in
                self?.surfaceTransitionModel.updateMorph(
                    easedProgress: easedProgress,
                    linearProgress: linearProgress,
                    followsFrame: true
                )
            },
            completion: { [weak self] in
                self?.finishCollapse()
            }
        )
    }

    private func finishCollapse() {
        catchableCollapseSurface = nil
        removeDismissalMonitors()
        isTransitioning = false
        isExpanded = false
        isPinned = false
        homeContent = .talk
        homeState.page = .talk
        presentedSurface = .fullCard
        // The open workspace holds its original display through retraction.
        // On close the pointer may already be resting on another display.
        rememberCursorDisplay()
        showIfPossible()
        // A reply still being spoken returns to the notch once the card that
        // covered it folds away.
        syncCaption()
        if hasDeferredConnectionSuggestion, let companionManager {
            let monitor = companionManager.contextualConnectorSuggestionMonitor
            monitor.refresh()
            if let suggestion = monitor.suggestion {
                handleConnectorSuggestionChange(suggestion)
            } else {
                hasDeferredConnectionSuggestion = false
            }
        }
    }

    /// Orders out every notch surface and resets interaction state. Unlike
    /// `collapseAndUnpin` this does NOT bring the tab back — used when the
    /// feature is disabled or being torn down.
    private func dismissEverything() {
        companionManager?.contextualConnectorSuggestionMonitor.dismissConnectionConfirmation()
        hasDeferredConnectionSuggestion = false
        catchableCollapseSurface = nil
        removeDismissalMonitors()
        cancelScheduledTransitions()
        frameAnimator.cancel()
        isTransitioning = false
        isExpanded = false
        hideFloatingHome()
        homeSpread = false
        isFloatingWorkspace = false
        isPinned = false
        isPillHovered = false
        presentedSurface = .fullCard
        pillPanel?.orderOut(nil)
        expandedPanel?.orderOut(nil)
    }

    // MARK: Frame morph

    /// Interpolates `panel.frame` on the main actor. AppKit's
    /// `animator().setFrame` is unreliable for borderless panels at this
    /// window level, so we drive the frames ourselves — but on the
    /// display's own refresh boundary via `NotchFrameAnimator`, not on a
    /// free-running timer.
    ///
    /// `onProgress` reports (easedProgress, linearProgress) once per tick
    /// so the SwiftUI surface can morph corner radius and content opacity
    /// on the exact same clock as the window frame.
    private func animateFrame(
        of panel: NSPanel,
        to target: CGRect,
        duration: TimeInterval,
        curve: NotchFrameAnimator.Curve = .easeOutCubic,
        onProgress: ((_ easedProgress: CGFloat, _ linearProgress: CGFloat) -> Void)? = nil,
        completion: (() -> Void)? = nil
    ) {
        frameAnimator.cancel()
        let source = panel.frame

        if duration <= 0 || prefersReducedMotion || framesAreEffectivelyEqual(source, target) {
            panel.setFrame(target, display: true, animate: false)
            onProgress?(1, 1)
            completion?()
            return
        }

        frameAnimator.animate(
            panel: panel,
            to: target,
            duration: duration,
            curve: curve,
            onProgress: onProgress,
            completion: completion
        )
    }

    private var prefersReducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || NotchUsageStore.shared.reducesMotion
    }

    private func framesAreEffectivelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5
            && abs(a.minY - b.minY) < 0.5
            && abs(a.width - b.width) < 0.5
            && abs(a.height - b.height) < 0.5
    }

    // MARK: Transition timers

    private func scheduleHoverExpand() {
        guard pendingClickOpenTask == nil else { return }
        cancelPendingHoverExpand()
        let cue = NotchOpenCue(kind: .hover, duration: NotchLayoutMath.hoverPreparationDuration)
        pillModel.openingCue = cue
        pillModel.reducesMotion = prefersReducedMotion
        pendingHoverExpandTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.hoverExpandDelayMilliseconds * 1_000_000)
            // Open only for a pointer that stopped on the notch. One still
            // moving is crossing it on the way somewhere else.
            while !Task.isCancelled {
                let before = NSEvent.mouseLocation
                try? await Task.sleep(nanoseconds: UInt64(NotchLayoutMath.hoverRestSample * 1_000_000_000))
                if NotchLayoutMath.pointerIsResting(from: before, to: NSEvent.mouseLocation) { break }
            }
            guard !Task.isCancelled, let self, self.pillModel.openingCue?.id == cue.id else { return }
            self.pendingHoverExpandTask = nil
            self.pillModel.openingCue = nil
            guard NSEvent.pressedMouseButtons == 0, !self.pillModel.isFileDragTargeted,
                  self.pillPanel?.frame.contains(NSEvent.mouseLocation) ?? true else { return }
            self.expandAfterHover()
        }
    }

    private func setMenuTracking(_ tracking: Bool) {
        isMenuTracking = tracking
        if tracking {
            cancelPendingGraceCollapse()
            return
        }
        // The menu closed with the pointer outside: leave as a normal exit would.
        guard isExpanded, !isPinned, !isAboutPopoverPresented,
              !isPointerOnHome(NSEvent.mouseLocation)
        else { return }
        scheduleGraceCollapse()
    }

    private func scheduleGraceCollapse() {
        cancelPendingGraceCollapse()
        guard !isMenuTracking else { return }
        pendingGraceCollapseTask = Task { [weak self] in
            let delay = self?.isFloatingWorkspace == true ? 320 : Self.mouseExitCollapseGraceMilliseconds
            try? await Task.sleep(nanoseconds: delay * 1_000_000)
            guard !Task.isCancelled, self?.isMenuTracking != true else { return }
            if let self, isFloatingWorkspace, isPointerOnHome(NSEvent.mouseLocation) { return }
            self?.collapseAndUnpin(catchable: true)
        }
    }

    private func isPointerOnHome(_ point: NSPoint) -> Bool {
        if let pillPanel, pillPanel.isVisible, pillPanel.frame.contains(point) { return true }
        guard let expandedPanel, expandedPanel.isVisible else { return false }
        if isTalkHomeOpen {
            // Hover covers the notes; the panel itself is plain geometry, so a
            // window that opened under a still pointer counts too.
            let window = expandedPanel.frame
            let drawn = CGRect(x: window.minX, y: window.maxY - min(talkContentHeight, window.height),
                               width: window.width, height: min(talkContentHeight, window.height))
            return isPointerOnTalkHome || NotchTalkLayout.panelFrame(in: drawn).contains(point)
        }
        return expandedPanel.frame.contains(point)
    }

    private func cancelPendingHoverExpand() {
        pendingHoverExpandTask?.cancel()
        pendingHoverExpandTask = nil
        if pillModel.openingCue?.kind == .hover { pillModel.openingCue = nil }
    }

    private func cancelPendingGraceCollapse() {
        pendingGraceCollapseTask?.cancel()
        pendingGraceCollapseTask = nil
    }

    /// Escape (local, card is key) and any mouse-down outside the card
    /// (global, another app or the desktop) both collapse. Idempotent.
    private func installDismissalMonitors() {
        if escapeKeyMonitor == nil {
            escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isExpanded, !self.isAboutPopoverPresented else { return event }
                guard event.keyCode == 53 else { return event }
                if self.presentedSurface == .caption, event.window !== self.expandedPanel { return event }
                if self.companionManager?.dismissTaskUpdatesForEscape(event) == true { return nil }
                if self.companionManager?.voiceState == .listening {
                    self.companionManager?.finishVoiceInputFromNotch()
                    return nil
                }
                self.collapseAndUnpin()
                return nil
            }
        }
        if localOutsideClickMonitor == nil {
            localOutsideClickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                guard let self, self.isExpanded,
                      !self.isAboutPopoverPresented,
                      self.presentedSurface != .fullChat,
                      self.presentedSurface != .caption,
                      event.window !== self.expandedPanel,
                      event.window !== self.pillPanel else { return event }
                self.collapseAndUnpin()
                // The clicked control still receives its original event.
                return event
            }
        }
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp]
            ) { [weak self] event in
                let eventType = event.type
                Task { @MainActor in
                    guard let self, self.isExpanded, !self.isAboutPopoverPresented else { return }
                    // A global monitor only fires for events HeyMate did not
                    // receive, so anything landing inside the card never gets
                    // here. The frame check covers the pill window and any
                    // other HeyMate panel sitting under the pointer.
                    let clickLocation = NSEvent.mouseLocation
                    // The caption talks while you keep working in that app.
                    if self.presentedSurface == .caption { return }
                    if self.presentedSurface == .fullChat {
                        self.handleFullChatOutsideClick(eventType, at: clickLocation)
                        return
                    }
                    guard eventType != .leftMouseUp else { return }
                    // The notch's window is taller than what is drawn in it.
                    if self.isTalkHomeOpen ? self.isPointerOnHome(clickLocation)
                        : self.expandedPanel?.frame.contains(clickLocation) == true { return }
                    self.collapseAndUnpin()
                }
            }
        }
    }

    /// A click on another app or the desktop puts the full chat away. A
    /// press that turns into a drag (a file on its way into the composer)
    /// does not.
    private func handleFullChatOutsideClick(_ eventType: NSEvent.EventType, at location: NSPoint) {
        switch eventType {
        case .leftMouseDown, .rightMouseDown:
            if expandedPanel?.frame.contains(location) == true {
                fullChatOutsidePressLocation = nil
                return
            }
            fullChatOutsidePressLocation = location
            if eventType == .rightMouseDown {
                fullChatOutsidePressLocation = nil
                collapseAndUnpin()
            }
        case .leftMouseUp:
            guard let pressed = fullChatOutsidePressLocation else { return }
            fullChatOutsidePressLocation = nil
            guard hypot(location.x - pressed.x, location.y - pressed.y) < 6 else { return }
            collapseAndUnpin()
        default:
            break
        }
    }

    private func removeDismissalMonitors() {
        fullChatOutsidePressLocation = nil
        if let escapeKeyMonitor {
            NSEvent.removeMonitor(escapeKeyMonitor)
        }
        escapeKeyMonitor = nil
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
        }
        outsideClickMonitor = nil
        if let localOutsideClickMonitor {
            NSEvent.removeMonitor(localOutsideClickMonitor)
        }
        localOutsideClickMonitor = nil
    }

    private func cancelScheduledTransitions() {
        cancelPendingHoverExpand()
        cancelPendingGraceCollapse()
        pendingClickOpenTask?.cancel()
        pendingClickOpenTask = nil
        pillModel.openingCue = nil
    }
}

/// Vsync-aligned window-frame animator. `CADisplayLink` (macOS 14+) fires
/// once per display refresh, so every interpolated `setFrame` is one the
/// screen is actually about to composite — the previous `Task.sleep(16.6ms)`
/// loop assumed 60 Hz and landed mid-refresh, which is what made the notch
/// morph judder on ProMotion. The link is invalidated the instant the
/// animation finishes or is cancelled: an idle menu-bar app must not keep
/// a run-loop source alive.
///
/// Kept in this file (not its own) so the Xcode project needs no new
/// target entry; it has exactly one owner — `NotchCompanionController`.
@MainActor
private final class NotchFrameAnimator: NSObject {

    /// Easing shape applied to linear time before interpolating the frame.
    /// Expanded surfaces use short bounded responses; compact status resizing
    /// keeps its smaller cubic motion.
    enum Curve {
        case easeOutCubic
        case easeOutExpo
        case easeInCubic
        case swoosh
        /// Swoosh for width and position; height additionally overshoots
        /// by ~3% and settles. The top edge stays flush with the bezel.
        case liquidOpen
        case surfaceOpen, surfaceClose, workspaceMorph
    }

    private weak var panel: NSPanel?
    private var displayLink: CADisplayLink?
    private var sourceFrame: CGRect = .zero
    private var targetFrame: CGRect = .zero
    private var animationDuration: TimeInterval = 0
    private var animationStartTime: CFTimeInterval = 0
    private var curve: Curve = .easeOutCubic
    private var onProgress: ((_ easedProgress: CGFloat, _ linearProgress: CGFloat) -> Void)?
    private var completion: (() -> Void)?

    func isAnimating(panel: NSPanel, to target: CGRect) -> Bool {
        displayLink != nil && self.panel === panel && targetFrame == target
    }

    /// Starts interpolating `panel.frame` toward `targetFrame`. Cancels any
    /// in-flight animation first. `completion` fires ONLY on a natural
    /// finish — a cancelled animation never completes, matching the old
    /// task-loop semantics the collapse path depends on.
    func animate(
        panel: NSPanel,
        to targetFrame: CGRect,
        duration: TimeInterval,
        curve: Curve,
        onProgress: ((_ easedProgress: CGFloat, _ linearProgress: CGFloat) -> Void)?,
        completion: (() -> Void)?
    ) {
        cancel()

        // On macOS a display link is minted from the NSScreen it should
        // track — use the panel's own screen so the morph ticks on the
        // refresh of the display the notch is actually on.
        guard let screen = panel.screen ?? NSScreen.main else {
            panel.setFrame(targetFrame, display: true, animate: false)
            onProgress?(1, 1)
            completion?()
            return
        }

        self.panel = panel
        self.sourceFrame = panel.frame
        self.targetFrame = targetFrame
        self.animationDuration = duration
        self.animationStartTime = CACurrentMediaTime()
        self.curve = curve
        self.onProgress = onProgress
        self.completion = completion

        let displayLink = screen.displayLink(target: self, selector: #selector(handleDisplayLinkTick(_:)))
        displayLink.add(to: .main, forMode: .common)
        self.displayLink = displayLink
    }

    func cancel() {
        displayLink?.invalidate()
        displayLink = nil
        panel = nil
        onProgress = nil
        completion = nil
    }

    /// The main run loop calls this selector outside Swift's actor executor.
    @objc nonisolated private func handleDisplayLinkTick(_ link: CADisplayLink) {
        let linkID = ObjectIdentifier(link)
        Task { @MainActor [weak self] in
            guard let self, let displayLink, ObjectIdentifier(displayLink) == linkID else { return }
            tick()
        }
    }

    private func tick() {
        guard let panel, let displayLink else { return }
        let elapsed = CACurrentMediaTime() - animationStartTime
        let linearProgress = CGFloat(min(elapsed / animationDuration, 1))
        let easedProgress = eased(linearProgress)

        let frame: CGRect
        if curve == .surfaceOpen || curve == .surfaceClose {
            frame = NotchLayoutMath.animatedSurfaceFrame(from: sourceFrame, to: targetFrame,
                progress: linearProgress, opening: curve == .surfaceOpen)
        } else if curve == .liquidOpen {
            frame = NotchLayoutMath.interpolatedRect(
                from: sourceFrame,
                to: targetFrame,
                widthProgress: easedProgress,
                heightProgress: NotchLayoutMath.liquidOpenHeightProgress(linearProgress: linearProgress)
            )
        } else {
            frame = NotchLayoutMath.interpolatedRect(
                from: sourceFrame,
                to: targetFrame,
                easedProgress: easedProgress
            )
        }
        panel.setFrame(frame, display: true, animate: false)
        if panel.hasShadow { panel.invalidateShadow() }
        onProgress?(easedProgress, linearProgress)

        if linearProgress >= 1 {
            // Land exactly on the target before reporting completion — the
            // final interpolated frame can sit a fraction of a point short.
            panel.setFrame(targetFrame, display: true, animate: false)
            if panel.hasShadow { panel.invalidateShadow() }
            onProgress?(1, 1)
            let completion = self.completion
            displayLink.invalidate()
            self.displayLink = nil
            self.panel = nil
            self.onProgress = nil
            self.completion = nil
            completion?()
        }
    }

    private func eased(_ linearProgress: CGFloat) -> CGFloat {
        switch curve {
        case .easeOutCubic: return NotchLayoutMath.easeOutCubic(linearProgress)
        case .easeOutExpo: return NotchLayoutMath.easeOutExpo(linearProgress)
        case .easeInCubic: return NotchLayoutMath.easeInCubic(linearProgress)
        case .swoosh, .liquidOpen: return NotchLayoutMath.swooshEase(linearProgress)
        case .surfaceOpen: return NotchLayoutMath.surfaceOpenProgress(linearProgress)
        case .surfaceClose: return NotchLayoutMath.surfaceMotionProgress(linearProgress)
        case .workspaceMorph: return NotchLayoutMath.workspaceMorphProgress(linearProgress)
        }
    }
}

/// Receives Finder drops at the AppKit window, independently of SwiftUI's
/// view registration and the replacement of the pill's content view.
private final class NotchFileDropPanel: NSPanel, NSDraggingDestination {
    var onDropFiles: (([URL]) -> Bool)?
    var onFileDragHover: ((Bool) -> Void)?

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let acceptsFile = acceptsFileDrag(sender)
        onFileDragHover?(acceptsFile)
        return acceptsFile ? .copy : []
    }

    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onFileDragHover?(false)
    }

    func draggingEnded(_ sender: any NSDraggingInfo) {
        onFileDragHover?(false)
    }

    func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        acceptsFileDrag(sender)
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onFileDragHover?(false)
        return onDropFiles?(NotchFileShelf.fileURLs(on: sender.draggingPasteboard)) ?? false
    }

    private func acceptsFileDrag(_ sender: any NSDraggingInfo) -> Bool {
        onDropFiles != nil && sender.draggingSourceOperationMask.contains(.copy)
            && sender.draggingPasteboard.availableType(from: [.fileURL]) != nil
    }
}

/// Reports hover and clicks even when another app has focus.
/// Type erasure avoids an optimized Swift compiler crash when it synthesizes
/// a generic NSHostingView subclass destructor.
/// Both roots are built once, so erasure doesn't disturb their model updates.
private final class NotchInteractionHostingView: NSHostingView<AnyView> {
    var onMouseEnter: (() -> Void)?
    var onMouseExit: (() -> Void)?

    /// Called on raw mouse-down BEFORE SwiftUI sees the event. Callers that
    /// don't need it leave this nil (e.g. the expanded card, where only real
    /// controls should handle clicks).
    var onClick: (() -> Void)?

    private var hoverTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Re-add on every updateTrackingAreas pass — AppKit calls this after
        // resizes/geometry changes and stale areas silently stop delivering.
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        hoverTrackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onMouseEnter?()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onMouseExit?()
    }

    /// The panel never activates HeyMate, so the first click is usually into
    /// a window that is not key. Deliver it, or that click only makes the
    /// panel key and the button under the pointer never fires.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // Fire our handler AND forward to super: super's handling is what
        // lets embedded SwiftUI controls (the card's buttons/tabs) keep
        // receiving the click normally.
        onClick?()
        super.mouseDown(with: event)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return super.accessibilityPerformPress() }
        onClick()
        return true
    }
}

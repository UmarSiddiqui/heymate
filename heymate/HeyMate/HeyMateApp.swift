//
//  HeyMateApp.swift
//  HeyMate
//
//  Notch-first companion app. No dock icon, no menu-bar item — the control
//  surface is the notch card (or a top-center fallback on non-notched Macs).
//

import SwiftUI

struct HeyMateApp: App {
    @NSApplicationDelegateAdaptor(CompanionAppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            AccountProtectedSettingsView(appDelegate: appDelegate)
        }
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Focus Drawing Follow-Ups") {
                    appDelegate.companionManager.explainerWindowController.focusFollowUps()
                }
                .keyboardShortcut(.return, modifiers: [.command, .option])
            }
        }
        #if DEBUG
        .commands {
            CommandMenu("Developer") {
                Button("Test Dictation Paste in 5 Seconds") {
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(5))
                        let text = "HeyMate insertion test."
                        let target = DictationInserter.captureTarget()
                        let before = DictationInserter.focusedDraftField()
                        RecentDraftRevision.invalidate()
                        let outcome = await DictationInserter.insertUsingShortcutTarget(text, target: target)
                        if CompanionManager.insertionLanded(outcome) {
                            try? await Task.sleep(for: .milliseconds(250))
                            RecentDraftRevision.record(text, replacing: before)
                        }
                        HeyMateLog.log("Dictation paste probe: \(outcome)")
                    }
                }
            }
        }
        #endif
    }
}

/// Manages the companion lifecycle: starts the voice pipeline and the notch
/// control surface on launch.
@MainActor
final class CompanionAppDelegate: NSObject, NSApplicationDelegate {
    lazy var companionManager = CompanionManager()
    private let account = HeyMateAccount.shared
    private let accountWindow = AccountGateWindowController()
    private var servicesStarted = false
    private var accountRelocked = false
    private var closingBrowserForQuit = false

    /// Hosted unit tests inject XCTest into the app before launch. Starting
    /// production services here can block XCTest itself (for example while
    /// Keychain waits), so leave the host idle and let the test runner drive it.
    private var isHostingUnitTests: Bool {
        NSClassFromString("XCTestCase") != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isHostingUnitTests else { return }
        guard !surrenderToRunningInstance() else { return }
        account.onAccessChange = { [weak self] allowed in
            guard let self else { return }
            if allowed {
                self.accountWindow.dismiss()
                self.startAuthorizedServices()
            } else if self.servicesStarted {
                // Revocation or an expired offline grant cannot leave the live app
                // running behind an account window. Detached work survives
                // termination under the existing runner contract.
                self.accountRelocked = true
                NSApp.terminate(nil)
            }
        }
        account.requestSignOut = { [weak self] in
            guard let self, self.canQuit() else { return }
            _ = self.account.signOut()
        }
        accountWindow.show(account: account)
        Task { await account.restore() }
    }

    private func startAuthorizedServices() {
        guard account.mayUseApp, !servicesStarted else { return }
        servicesStarted = true
        MateEngine.migrateRetiredSelection()

        HeyMateLog.log("🎯 HeyMate: Starting...")
        HeyMateLog.log("🎯 HeyMate: Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown")")

        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 0])

        UsageAnalytics.onConsentChange = { defaults in
            HeyMateMCPServer.syncAnalyticsConfiguration(defaults: defaults)
        }
        HeyMateAnalytics.configure()
        HeyMateAnalytics.trackAppOpened()

        DispatchQueue.global(qos: .utility).async {
            let removedCount = DetachedAgentRunnerDiagnosticLogs.pruneStaleLogs()
            if removedCount > 0 {
                HeyMateLog.log("🎯 HeyMate: Pruned \(removedCount) stale agent-runner logs")
            }
        }

        // Scratch QA runs use their selected Mac voice and must not download
        // large optional voice models into the user's installation.
        if !HeyMateDataDirectory.isHostingTests {
            Task { await OnDeviceVoiceModelStore.shared.downloadAll() }
        }
        companionManager.start()
        companionManager.phonePilot.attach(companionManager)
        let launchArguments = ProcessInfo.processInfo.arguments
        if launchArguments.contains("--detached-chat") {
            DesktopWindowPlacement.isAttached = false
        }
        if launchArguments.contains("--show-chat") || launchArguments.contains("--detached-chat") {
            companionManager.openDesktopWindow(section: .chat)
        }
        if (try? MateAgentEngineConfiguration.load().resolveLaunchConfiguration()) == nil {
            companionManager.openDesktopWindow(section: .settings)
            DesktopSection.openSettings(tab: DesktopSettingsTab.brain.rawValue)
        }
        AppPresencePreferences.shared.applyOnLaunch()
        AppUpdateController.shared.start()
    }

    /// Every copy of HeyMate carries the same bundle identifier — a stale build
    /// on the Desktop, an older one in /Applications, the Debug product in
    /// DerivedData — and Launch Services will happily run each of them at once,
    /// leaving the user with two notch cards fighting over the same hotkeys and
    /// the same on-disk state. Whichever copy launched first keeps the session;
    /// any later copy hands over and exits before starting a single service.
    ///
    /// Returns `true` when this process is bowing out.
    private func surrenderToRunningInstance() -> Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }

        let ownProcessIdentifier = ProcessInfo.processInfo.processIdentifier
        let incumbent = NSRunningApplication
            .runningApplications(withBundleIdentifier: identifier)
            .first { other in
                guard other.processIdentifier != ownProcessIdentifier else { return false }
                // Two copies launched together each see the other, so pick a
                // stable winner instead of letting both quit: the earlier launch
                // date wins, and identical dates fall back to the lower pid.
                guard let otherLaunch = other.launchDate else { return false }
                guard let ownLaunch = NSRunningApplication.current.launchDate else { return true }
                if otherLaunch != ownLaunch { return otherLaunch < ownLaunch }
                return other.processIdentifier < ownProcessIdentifier
            }

        guard let incumbent else { return false }

        HeyMateLog.log("🎯 HeyMate: Already running as pid \(incumbent.processIdentifier) from \(incumbent.bundleURL?.path ?? "an unknown path") — this copy is quitting.")
        incumbent.activate()
        // Nothing has been started yet, so leave immediately rather than going
        // through NSApp.terminate and the teardown path for a live session.
        exit(0)
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !isHostingUnitTests, servicesStarted else { return }
        companionManager.stop()
        companionManager.phonePilot.stop()
        MateAgentServeBackend.shared.stop()
    }

    /// Verified detached execute legs survive Cmd-Q. Planning, legacy work, and
    /// launch races still stay attached to HeyMate and must finish or cancel.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard canQuit() else { return .terminateCancel }
        guard !isHostingUnitTests, servicesStarted, IsolatedBrowserWorkers.shared.hasPersistentBrowserToClose else {
            return .terminateNow
        }
        if !closingBrowserForQuit {
            closingBrowserForQuit = true
            Task {
                await IsolatedBrowserWorkers.shared.closePersistentBrowsers()
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    private func canQuit() -> Bool {
        guard !isHostingUnitTests, servicesStarted, !accountRelocked else { return true }
        if companionManager.isMateAgentTurnInFlight {
            companionManager.openDesktopWindow(section: .chat)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "HeyMate Agent is still working"
            alert.informativeText = "Keep HeyMate open until this turn finishes, or stop it from the chat before quitting."
            alert.addButton(withTitle: "Show chat")
            alert.runModal()
            return false
        }
        let activeCount = companionManager.activeProcessBackedAgentRunCount
        guard activeCount > 0 else { return true }

        companionManager.openDesktopWindow(section: .chat)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = activeCount == 1
            ? "An agent is still working"
            : "\(activeCount) agents are still working"
        alert.informativeText = "HeyMate must stay open while an agent is planning or still starting. Cancel it from Agents if you need to quit now. Work already underway can keep running after HeyMate closes."
        alert.addButton(withTitle: "Show Agents")
        alert.runModal()
        return false
    }

    /// macOS delivers `heymate://` URLs here: connector OAuth callbacks
    /// from the browser, and `heymate://open/<section>` links that open the
    /// desktop window straight to a page.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard account.mayUseApp else { accountWindow.show(account: account); continue }
            companionManager.handleDeepLink(url)
        }
    }

    /// Clicking the Dock icon while the desktop window is closed should
    /// bring it back rather than doing nothing. Only reachable while the
    /// window is open, since that is the only time the app has a Dock tile.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard account.mayUseApp else { accountWindow.show(account: account); return true }
        guard !hasVisibleWindows else { return true }
        companionManager.openDesktopWindow()
        return true
    }

}

private struct AccountProtectedSettingsView: View {
    let appDelegate: CompanionAppDelegate
    @ObservedObject private var account = HeyMateAccount.shared

    var body: some View {
        Group {
            if account.mayUseApp {
                DesktopSettingsView(companionManager: appDelegate.companionManager)
                    .frame(minWidth: 820, minHeight: 560)
            } else {
                AccountGateView(account: account).frame(width: 520, height: 550)
            }
        }
    }
}

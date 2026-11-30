//
//  AppPresencePreferences.swift
//  HeyMate
//
//  Three preferences about how visible HeyMate is to the rest of the system:
//  whether it keeps a Dock icon, whether it launches at login, and whether its
//  ambient surfaces (notch tab, notch card, cursor overlay) are captured by
//  screen recordings and screenshots.
//
//  They live together because all three are "how does this app present itself"
//  rather than "how does it behave", and because Show in Dock and the desktop
//  window both drive the same activation policy and would otherwise fight.
//

import AppKit
import Combine
import Foundation
import ServiceManagement

@MainActor
protocol LoginItemManaging {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
    func openLoginItemsSettings()
}

extension SMAppService: LoginItemManaging {
    func openLoginItemsSettings() { Self.openSystemSettingsLoginItems() }
}

/// Where HeyMate lives on a display with no camera housing.
enum NoNotchPlacement: String, CaseIterable, Identifiable {
    /// A black tab flush with the top edge, sized like the menu bar, that
    /// stands in for the hardware notch.
    case fakeNotch
    /// A status item in the menu bar; the card drops below it.
    case menuBar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fakeNotch: return "Fake notch"
        case .menuBar: return "Menu bar"
        }
    }
}

@MainActor
final class AppPresencePreferences: ObservableObject {

    static let shared = AppPresencePreferences()

    private static let showsInDockKey = "showsInDock"
    private static let appearsInScreenRecordingsKey = "appearsInScreenRecordings"
    private static let noNotchPlacementKey = "noNotchPlacement"

    /// On by default, so HeyMate is easy to find and quit like any app. The
    /// bundle still ships as an `LSUIElement` (no Dock bounce before launch
    /// settles); off, the Dock tile appears only while the desktop window is
    /// open and the notch is the app's home.
    @Published var showsInDock: Bool {
        didSet {
            guard showsInDock != oldValue else { return }
            UserDefaults.standard.set(showsInDock, forKey: Self.showsInDockKey)
            applyActivationPolicy()
        }
    }

    private let loginItemService: any LoginItemManaging
    @Published private(set) var loginItemStatus: SMAppService.Status
    @Published private(set) var loginItemError: String?

    var launchesAtLogin: Bool { loginItemStatus == .enabled }
    var loginItemSubtitle: String? {
        loginItemError ?? (loginItemStatus == .requiresApproval ? "Enable in System Settings." : nil)
    }

    /// On by default, which is the behavior the app already had — the notch
    /// and cursor overlay show up in QuickTime, Zoom, and screenshots. Off
    /// sets `sharingType = .none` on those panels so a demo recording or a
    /// shared screen shows the user's work without HeyMate on top of it.
    @Published var appearsInScreenRecordings: Bool {
        didSet {
            guard appearsInScreenRecordings != oldValue else { return }
            UserDefaults.standard.set(appearsInScreenRecordings, forKey: Self.appearsInScreenRecordingsKey)
            applyScreenRecordingVisibilityToRegisteredWindows()
        }
    }

    /// Only matters on displays without a notch. Fake notch by default so a
    /// MacBook Air, iMac, or external display gets the same surface.
    @Published var noNotchPlacement: NoNotchPlacement {
        didSet {
            guard noNotchPlacement != oldValue else { return }
            UserDefaults.standard.set(noNotchPlacement.rawValue, forKey: Self.noNotchPlacementKey)
        }
    }

    /// Weak boxes so a closed panel does not keep this object alive or crash
    /// when the preference flips after it is gone.
    private final class WeakWindowBox {
        weak var window: NSWindow?
        init(_ window: NSWindow) { self.window = window }
    }

    private var ambientWindows: [WeakWindowBox] = []

    init(loginItemService: any LoginItemManaging = SMAppService.mainApp) {
        self.loginItemService = loginItemService
        loginItemStatus = loginItemService.status
        let defaults = UserDefaults.standard
        showsInDock = defaults.object(forKey: Self.showsInDockKey) == nil
            ? true
            : defaults.bool(forKey: Self.showsInDockKey)
        noNotchPlacement = defaults.string(forKey: Self.noNotchPlacementKey)
            .flatMap(NoNotchPlacement.init(rawValue:)) ?? .fakeNotch
        appearsInScreenRecordings = defaults.object(forKey: Self.appearsInScreenRecordingsKey) == nil
            ? true
            : defaults.bool(forKey: Self.appearsInScreenRecordingsKey)
    }

    /// Called once on launch, after the notch surface exists.
    func applyOnLaunch() {
        applyActivationPolicy()
        refreshLoginItemStatus()
    }

    // MARK: Dock presence

    /// The policy the app should sit at when no desktop window is open.
    /// `HeyMateDesktopWindowController` reads this when it restores the
    /// policy on close, so closing the window with Show in Dock on does not
    /// yank the Dock tile away.
    var restingActivationPolicy: NSApplication.ActivationPolicy {
        showsInDock ? .regular : .accessory
    }

    private func applyActivationPolicy() {
        // Never demote while a real window is on screen — that would strip
        // the menu bar out from under a window the user is looking at.
        let hasVisibleOrdinaryWindow = NSApp.windows.contains { window in
            window.isVisible && window.styleMask.contains(.titled)
        }
        guard !hasVisibleOrdinaryWindow || showsInDock else { return }
        NSApp.setActivationPolicy(restingActivationPolicy)
    }

    // MARK: Login item

    func refreshLoginItemStatus() {
        let status = loginItemService.status
        guard status != loginItemStatus else { return }
        loginItemStatus = status
        loginItemError = nil
    }

    /// macOS owns the saved state. Register only after an explicit request.
    func setLaunchesAtLogin(_ enabled: Bool) {
        loginItemError = nil
        defer {
            refreshLoginItemStatus()
            if enabled, loginItemStatus == .requiresApproval {
                loginItemError = nil
                loginItemService.openLoginItemsSettings()
            }
        }
        do {
            switch (enabled, loginItemService.status) {
            case (true, .enabled), (true, .requiresApproval), (false, .notRegistered), (false, .notFound):
                break
            case (true, _):
                try loginItemService.register()
            case (false, _):
                try loginItemService.unregister()
            }
        } catch {
            loginItemError = "Couldn’t update Login Items."
            HeyMateLog.log("⚠️ HeyMate: Failed to update login item registration: \(error)")
        }
    }

    // MARK: Screen recording visibility

    /// Ambient surfaces call this as they are created. Registration also
    /// applies the current preference immediately, so a panel built after the
    /// user turned recording visibility off is born hidden.
    func registerAmbientWindow(_ window: NSWindow) {
        ambientWindows.removeAll { $0.window == nil }
        guard !ambientWindows.contains(where: { $0.window === window }) else { return }
        ambientWindows.append(WeakWindowBox(window))
        window.sharingType = appearsInScreenRecordings ? .readOnly : .none
    }

    private func applyScreenRecordingVisibilityToRegisteredWindows() {
        ambientWindows.removeAll { $0.window == nil }
        let sharingType: NSWindow.SharingType = appearsInScreenRecordings ? .readOnly : .none
        for box in ambientWindows {
            box.window?.sharingType = sharingType
        }
    }
}

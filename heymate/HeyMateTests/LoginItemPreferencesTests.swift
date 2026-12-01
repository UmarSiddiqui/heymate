import ServiceManagement
import Testing
@testable import HeyMate

@MainActor
struct LoginItemPreferencesTests {
    @Test(arguments: [SMAppService.Status.requiresApproval, .notRegistered])
    func statusRefreshRespectsSystemSettings(status: SMAppService.Status) {
        let service = TestLoginItem(status: .enabled)
        let preferences = AppPresencePreferences(loginItemService: service)
        #expect(preferences.launchesAtLogin)

        service.status = status
        preferences.refreshLoginItemStatus()
        #expect(!preferences.launchesAtLogin)
        #expect(service.actions.isEmpty)

        let relaunched = AppPresencePreferences(loginItemService: service)
        relaunched.refreshLoginItemStatus()
        #expect(!relaunched.launchesAtLogin)
        #expect(service.actions.isEmpty)
    }

    @Test func explicitToggleRegistersAndUnregisters() {
        let service = TestLoginItem(status: .notRegistered)
        let preferences = AppPresencePreferences(loginItemService: service)
        preferences.setLaunchesAtLogin(true)
        #expect(preferences.launchesAtLogin)
        preferences.setLaunchesAtLogin(false)
        #expect(!preferences.launchesAtLogin)
        #expect(service.actions == [.register, .unregister])
    }

    @Test func enablingAnUnapprovedItemOpensSystemSettings() {
        let service = TestLoginItem(status: .requiresApproval)
        let preferences = AppPresencePreferences(loginItemService: service)
        preferences.setLaunchesAtLogin(true)
        #expect(service.actions == [.openSettings])
        #expect(!preferences.launchesAtLogin)
        #expect(preferences.loginItemSubtitle != nil)

        service.status = .enabled
        preferences.refreshLoginItemStatus()
        #expect(preferences.launchesAtLogin)
        #expect(preferences.loginItemSubtitle == nil)
    }

    @Test func failedRegistrationKeepsTheActualState() {
        let service = TestLoginItem(status: .notRegistered)
        service.rejectsRegistration = true
        let preferences = AppPresencePreferences(loginItemService: service)

        preferences.setLaunchesAtLogin(true)
        #expect(!preferences.launchesAtLogin)
        #expect(preferences.loginItemError != nil)
    }
}

@MainActor
private final class TestLoginItem: LoginItemManaging {
    enum Action { case register, unregister, openSettings }
    enum TestError: Error { case denied }
    var status: SMAppService.Status
    var actions: [Action] = []
    var rejectsRegistration = false

    init(status: SMAppService.Status) { self.status = status }

    func register() throws {
        actions.append(.register)
        if rejectsRegistration { throw TestError.denied }
        status = .enabled
    }

    func unregister() throws {
        actions.append(.unregister)
        status = .notRegistered
    }

    func openLoginItemsSettings() { actions.append(.openSettings) }
}

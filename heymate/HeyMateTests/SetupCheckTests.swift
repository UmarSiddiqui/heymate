import Foundation
import Testing
@testable import HeyMate

@MainActor
struct SetupCheckTests {
    private let required: [HeyMatePermission] = [.microphone, .screenRecording, .accessibility]

    @Test func missingPermissionsComeFirstWithTheirSettingsPage() {
        let rows = SetupCheck.rows(granted: [.microphone], required: required,
                                   signedInProviders: ["Claude"], currentProviderName: "Claude", aiTest: .notRun)
        #expect(rows.map(\.id) == ["permission.microphone", "permission.screenRecording", "permission.accessibility", "ai.signIn", "ai.answers"])
        #expect(rows[0].state == .ok)
        #expect(rows[0].fix == nil)
        #expect(rows[1].state == .missing)
        #expect(rows[1].fix == .openSettings(.screenRecording))
        #expect(rows[2].fix == .openSettings(.accessibility))
        #expect(SetupCheck.summary(rows) == "2 things need a look.")
    }

    @Test func noSignInOffersSignIn() {
        let rows = SetupCheck.rows(granted: Set(required), required: required,
                                   signedInProviders: [], currentProviderName: "", aiTest: .failed("sign in to an AI first."))
        let signIn = rows.first { $0.id == "ai.signIn" }
        #expect(signIn?.state == .missing)
        #expect(signIn?.fix == .signIn)
        #expect(rows.last?.fix == .signIn)
        #expect(SetupCheck.summary(rows) == "2 things need a look.")
    }

    @Test func allGoodSaysSo() {
        let rows = SetupCheck.rows(granted: Set(required), required: required,
                                   signedInProviders: ["ChatGPT", "Claude"], currentProviderName: "Claude",
                                   aiTest: .answered(milliseconds: 1840))
        #expect(rows.allSatisfy { $0.state == .ok })
        #expect(rows.first { $0.id == "ai.signIn" }?.detail == "Signed in: ChatGPT, Claude. HeyMate uses Claude.")
        #expect(rows.last?.detail == "Answered in 1.8 s.")
        #expect(SetupCheck.summary(rows) == "Everything's ready.")
    }

    @Test func untestedAIIsNotCountedAsMissing() {
        let rows = SetupCheck.rows(granted: Set(required), required: required,
                                   signedInProviders: ["Claude"], currentProviderName: "", aiTest: .notRun)
        #expect(rows.last?.state == .checking)
        #expect(SetupCheck.summary(rows) == "Nothing missing so far.")
        #expect(rows.first { $0.id == "ai.signIn" }?.detail == "Signed in: Claude. HeyMate uses Claude.")
    }

    @Test func timesReadNaturally() {
        #expect(SetupCheck.formatted(420) == "420 ms")
        #expect(SetupCheck.formatted(2500) == "2.5 s")
    }
}

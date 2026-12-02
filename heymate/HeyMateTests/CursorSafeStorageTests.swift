import Foundation
import Testing
@testable import HeyMate

struct CursorSafeStorageTests {
    /// Made with a dummy password: PBKDF2-SHA1("peanuts", "saltysalt", 1003) + AES-128-CBC, IV of spaces.
    private let sample = "cursor-safe-storage:v1:djEwOLbffB+8Rs09shUaOZqKOA=="

    @Test func decryptsGrokBuildTokens() {
        #expect(CursorSafeStorage.decrypt(sample, password: Data("peanuts".utf8)) == "hello.token-123")
        #expect(CursorSafeStorage.decrypt(sample, password: Data("wrong".utf8)) != "hello.token-123")
    }

    @Test func plainTokensPassThroughWithoutAsking() throws {
        let defaults = UserDefaults(suiteName: "CursorSafeStorageTests-\(UUID().uuidString)")!
        #expect(try CursorSafeStorage.decrypt("plain-token", interactive: false, defaults: defaults) == "plain-token")
    }

    @Test func backgroundReadsNeverAskBeforeTheFirstAllow() {
        let defaults = UserDefaults(suiteName: "CursorSafeStorageTests-\(UUID().uuidString)")!
        #expect(throws: NotchUsageFailure.self) {
            try CursorSafeStorage.decrypt(sample, interactive: false, defaults: defaults)
        }
    }
}

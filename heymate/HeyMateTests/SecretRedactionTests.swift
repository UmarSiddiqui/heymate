import Foundation
import Testing
@testable import HeyMate

// Fake keys are built by joining pieces so no scanner mistakes this file for
// one holding a real credential.
private let fakeAnthropicKey = "sk-" + "ant-" + "test0000example"
private let fakeGitHubToken = "ghp" + "_" + "test0000example"
private let fakeJWT = "eyJ" + "hbGciOi.eyJzdWIi.c2lnbmF0dXJl"

struct SecretRedactionTests {
    @Test func credentialShapesAreReplaced() {
        let line = "request failed: Authorization: Bearer \(fakeAnthropicKey) body api_key=\"abc123\" --token zzz \(fakeGitHubToken) \(fakeJWT)"
        let redacted = SecretRedaction.redact(line)
        #expect(!redacted.contains(fakeAnthropicKey))
        #expect(!redacted.contains("abc123"))
        #expect(!redacted.contains("zzz"))
        #expect(!redacted.contains(fakeGitHubToken))
        #expect(!redacted.contains(fakeJWT))
        #expect(redacted.contains("Authorization: Bearer [REDACTED]"))
        #expect(redacted.contains("api_key=\"[REDACTED]"))
    }

    @Test func privateKeyBlocksGoWhole() {
        let block = "-----BEGIN " + "PRIVATE KEY-----\nMIIabc\n-----END " + "PRIVATE KEY-----"
        #expect(SecretRedaction.redact("key: \(block) done") == "key: [REDACTED] done")
    }

    @Test func ordinaryLogLinesAreUntouched() {
        for line in [
            "🚗 Drive: step 3 via model — read window 40 ms · AI answer 2.8 s",
            "Talk: 1200 input tokens, 300 output tokens",
            "🔑 Calendar request answered: granted=true, status 0 → 3",
            "Opened the task list at disk-usage view",
        ] {
            #expect(SecretRedaction.redact(line) == line)
        }
    }

    @Test func receiptsAndTheRunnerJournalStillRedact() {
        let details = AgentReceiptPrivacy.privateToolDetails("run --api-key \(fakeAnthropicKey)")
        #expect(!details.contains(fakeAnthropicKey))
    }

    @Test func theAppLogFileNeverHoldsAKey() async throws {
        let marker = "redaction-check-\(UUID().uuidString)"
        HeyMateLog.log("\(marker) failed with api_key=\(fakeAnthropicKey)")
        var contents = ""
        for _ in 0..<60 {
            contents = (try? String(contentsOf: HeyMateLog.fileURL, encoding: .utf8)) ?? ""
            if contents.contains(marker) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let line = try #require(contents.split(separator: "\n").last { $0.contains(marker) })
        #expect(line.contains("api_key=[REDACTED]"))
        #expect(!line.contains(fakeAnthropicKey))
    }
}

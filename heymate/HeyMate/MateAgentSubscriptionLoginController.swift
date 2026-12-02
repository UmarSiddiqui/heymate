import AppKit
import Foundation
import Combine

/// MateAgent owns OAuth and its tokens. HeyMate displays only the one-time code and
/// opens the provider page after a separate user action.
@MainActor
final class MateAgentSubscriptionLoginController: ObservableObject {
    /// One sign-in for the whole app, so it survives the settings panel
    /// closing while the person is in the browser approving it.
    static let shared = MateAgentSubscriptionLoginController()
    enum State: Equatable { case idle, starting, awaitingApproval, connected, expired, denied, cancelled, failed }
    typealias Request = @MainActor (String, String, Duration) async throws -> JSONValue
    @Published private(set) var state: State = .idle
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var userCode: String?
    @Published private(set) var verificationURL: URL?
    private let prepare: @MainActor (MateAgentEngineConfiguration) async throws -> Void
    private let request: Request
    private let sleep: @MainActor (Duration) async throws -> Void
    private var generation = UUID()
    private var provider = "openai-codex"
    private var sessionID: String?
    private var pollTask: Task<Void, Never>?
    private var clipboardTask: Task<Void, Never>?
    /// The clipboard's change count and text; injectable for tests.
    var readClipboard: @MainActor () -> (Int, String?) = {
        (NSPasteboard.general.changeCount, NSPasteboard.general.string(forType: .string))
    }

    init(prepare: (@MainActor (MateAgentEngineConfiguration) async throws -> Void)? = nil,
         request: Request? = nil,
         sleep: (@MainActor (Duration) async throws -> Void)? = nil) {
        self.prepare = prepare ?? { configuration in
            let launch = try configuration.resolveLaunchConfiguration()
            let backend = MateAgentServeBackend.shared
            do { _ = try await backend.start(configuration: launch) }
            catch MateAgentServeBackend.Failure.alreadyRunningDifferentProfile {
                guard await backend.shutdown() else { throw MateAgentServeBackend.Failure.notRunning }
                _ = try await backend.start(configuration: launch)
            }
        }
        self.request = request ?? { path, method, timeout in
            try await MateAgentServeBackend.shared.requestHTTP(path: path, method: method, timeout: timeout)
        }
        self.sleep = sleep ?? { try await ContinuousClock().sleep(for: $0) }
    }

    func start(_ configuration: MateAgentEngineConfiguration, provider: String = "openai-codex") async {
        guard ["openai-codex", "anthropic"].contains(provider) else { return }
        self.provider = provider
        guard !busy else { return }
        let owned = UUID()
        generation = owned
        busy = true; state = .starting
        status = "Starting subscription sign-in…"
        userCode = nil; verificationURL = nil
        do {
            try await prepare(configuration)
            guard generation == owned else { return }
            let result = try await request("/api/providers/oauth/" + provider + "/start", "POST", .seconds(20))
            // Even a closed view must cancel a start response that arrived late.
            guard case .object(let fields) = result,
                  case .string(let id) = fields["session_id"], Self.validSessionID(id) else { throw LoginFailure.invalidResponse }
            guard generation == owned else {
                _ = try? await request("/api/providers/oauth/sessions/" + id, "DELETE", .seconds(10))
                return
            }
            sessionID = id
            guard case .string(let address) = fields["verification_url"], let url = Self.officialURL(address),
                  let expires = Self.integer(fields["expires_in"], range: 1...900),
                  let interval = Self.integer(fields["poll_interval"], range: 3...30) else { throw LoginFailure.invalidResponse }
            if provider == "openai-codex" {
                guard fields["flow"] == .string("device_code"), url.host == "auth.openai.com",
                      case .string(let code) = fields["user_code"],
                      code.range(of: #"^[A-Za-z0-9-]{3,64}$"#, options: .regularExpression) != nil else { throw LoginFailure.invalidResponse }
                userCode = code
            } else {
                guard fields["flow"] == .string("authorization_code"), url.host == "claude.ai" else { throw LoginFailure.invalidResponse }
            }
            verificationURL = url
            state = .awaitingApproval
            status = provider == "anthropic" ? "Open Claude sign-in, then paste the authorization code here." : "Open ChatGPT sign-in, enter this code, then return here."
            pollTask = Task { [weak self] in
                guard let self else { return }
                await self.poll(id: id, generation: owned, expires: expires, interval: interval)
            }
            if provider == "anthropic" { watchClipboard(generation: owned) }
        } catch {
            guard generation == owned else { return }
            if let id = sessionID { _ = try? await request("/api/providers/oauth/sessions/" + id, "DELETE", .seconds(10)) }
            sessionID = nil; busy = false; state = .failed
            userCode = nil; verificationURL = nil
            // Provider errors and status cards can contain credential fragments.
            status = "Subscription sign-in could not start. Check your connection and account, then try again."
        }
    }

    private func poll(id: String, generation owned: UUID, expires: Int, interval: Int) async {
        let deadline = ContinuousClock.now + .seconds(expires)
        do {
            while generation == owned && ContinuousClock.now < deadline {
                try await sleep(.seconds(interval))
                try Task.checkCancellation()
                guard generation == owned else { return }
                let response = try await request("/api/providers/oauth/" + provider + "/poll/" + id, "GET", .seconds(10))
                guard case .object(let fields) = response, fields["session_id"] == .string(id),
                      case .string(let value) = fields["status"] else { throw LoginFailure.invalidResponse }
                guard generation == owned else { return }
                switch value {
                case "pending": continue
                case "approved": finish(.connected, "Subscription connected. HeyMate is ready."); return
                case "expired": finish(.expired, "The sign-in code expired. Request a new code to try again."); return
                case "denied": finish(.denied, "\(providerName) sign-in was declined. You can sign in again."); return
                case "error":
                    let reason: String? = if case .string(let value) = fields["reason"] { value } else { nil }
                    finish(.failed, Self.failureMessage(reason: reason, providerName: providerName)); return
                default: throw LoginFailure.invalidResponse
                }
            }
            guard generation == owned else { return }
            _ = try? await request("/api/providers/oauth/sessions/" + id, "DELETE", .seconds(10))
            finish(.expired, "The sign-in code expired. Request a new code to try again.")
        } catch {
            guard generation == owned else { return }
            _ = try? await request("/api/providers/oauth/sessions/" + id, "DELETE", .seconds(10))
            finish(.failed, "Could not confirm \(providerName) sign-in. Check the connection before trying again.")
        }
    }

    /// Claude shows the authorization code on a page for the person to copy.
    /// The moment it lands on the clipboard, finish sign-in with it, so
    /// there is nothing to paste and nothing lost if the panel closed.
    private func watchClipboard(generation owned: UUID) {
        clipboardTask?.cancel()
        let baseline = readClipboard().0
        clipboardTask = Task { [weak self] in
            var seen = baseline
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                guard let self, self.generation == owned, self.busy, self.state == .awaitingApproval else { return }
                let (count, text) = self.readClipboard()
                guard count != seen else { continue }
                seen = count
                guard let code = text.flatMap(Self.claudeAuthorizationCode) else { continue }
                await self.submitCode(code)
                self.status = "Found the code you copied. Completing Claude sign-in…"
                return
            }
        }
    }

    /// Claude's code looks like `<code>#<state>`: two long URL-safe tokens.
    nonisolated static func claudeAuthorizationCode(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[A-Za-z0-9_-]{16,}#[A-Za-z0-9_-]{8,}$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    func cancel() async {
        guard busy else { return }
        generation = UUID()
        pollTask?.cancel(); pollTask = nil
        clipboardTask?.cancel(); clipboardTask = nil
        let id = sessionID
        sessionID = nil
        userCode = nil; verificationURL = nil
        // Keep setup locked until the server has acknowledged cancellation.
        var cancelled = true
        if let id {
            do { _ = try await request("/api/providers/oauth/sessions/" + id, "DELETE", .seconds(10)) }
            catch { cancelled = false }
        }
        finish(.cancelled, cancelled ? "Sign-in cancelled." : "Sign-in closed, but server cancellation could not be confirmed. The code will expire; do not approve it.")
    }

    func resetStatus() {
        guard !busy else { return }
        state = .idle; status = ""; userCode = nil; verificationURL = nil
    }

    private func finish(_ state: State, _ message: String) {
        self.state = state; status = message; busy = false
        userCode = nil; verificationURL = nil; sessionID = nil; pollTask = nil
        clipboardTask?.cancel(); clipboardTask = nil
    }
    private var providerName: String { provider == "anthropic" ? "Claude" : "ChatGPT" }

    /// Only the engine's fixed reason codes are mapped; anything else gets the generic line.
    static func failureMessage(reason: String?, providerName: String) -> String {
        switch reason {
        case "code_rejected": return "\(providerName) rejected that code. Sign in again and paste the whole code shown after you approve."
        case "code_mismatch": return "That code belongs to an earlier sign-in. Sign in again and paste the newest code."
        case "code_missing": return "No authorization code was found. Paste the whole code \(providerName) shows after you approve."
        case "network": return "Could not reach \(providerName). Check your connection, then sign in again."
        default: return "\(providerName) could not complete sign-in. Check your account and connection, then sign in again."
        }
    }
    private static func validSessionID(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil
    }
    func submitCode(_ code: String) async {
        guard busy, provider == "anthropic", let id = sessionID, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            _ = try await MateAgentServeBackend.shared.requestHTTP(
                path: "/api/providers/oauth/sessions/" + id + "/code", method: "POST", body: .object(["code": .string(code)]))
            status = "Completing Claude sign-in…"
        } catch { status = "Could not submit authorization code. Try again." }
    }
    static func officialURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme == "https", url.user == nil,
              url.password == nil, url.port == nil, url.fragment == nil else { return nil }
        if url.host == "auth.openai.com", url.path == "/codex/device", url.query == nil { return url }
        if url.host == "claude.ai", url.path == "/oauth/authorize", url.query != nil { return url }
        return nil
    }
    private static func integer(_ value: JSONValue?, range: ClosedRange<Int>) -> Int? {
        guard case .number(let number) = value, number.isFinite, number.rounded() == number,
              number >= Double(range.lowerBound), number <= Double(range.upperBound) else { return nil }
        return Int(number)
    }
    private enum LoginFailure: Error { case invalidResponse }
}

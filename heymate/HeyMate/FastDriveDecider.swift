import Foundation

/// Drive steps on a small, fast model through the person's ChatGPT sign-in
/// (the Codex login in ~/.codex/auth.json), streamed so the first step can
/// run while the model is still writing the next. A step answers in about
/// 1 s here, against 4 to 6 s through the mate's own agent model.
///
/// When there is no ChatGPT sign-in, or the call fails before any text
/// arrives, the step goes to the fallback decider instead.
@MainActor
final class FastDriveDecider: DriveStepDeciding {
    static let model = "gpt-6-luna"
    static let endpoint = URL(string: "https://chatgpt.com/backend-api/codex/responses")!
    /// Off switch, for comparing against the agent model.
    static let disabledKey = "heymate.drive.fastModelDisabled"

    private let fallback: any DriveStepDeciding
    /// Once the fast model fails (signed out, rate limited), the rest of
    /// this drive stays on the fallback instead of failing every step.
    private var useFallback = false

    init(fallback: any DriveStepDeciding) {
        self.fallback = fallback
    }

    struct Credentials: Equatable {
        let accessToken: String
        let accountID: String?
    }

    /// The ChatGPT sign-in Codex keeps, read only. Nil when signed out or
    /// signed in with an API key instead.
    nonisolated static func credentials(environment: [String: String] = ProcessInfo.processInfo.environment) -> Credentials? {
        let root = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        guard let data = try? Data(contentsOf: root.appendingPathComponent("auth.json")) else { return nil }
        return credentials(fromAuthJSON: data)
    }

    nonisolated static func credentials(fromAuthJSON data: Data) -> Credentials? {
        guard let auth = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = auth["tokens"] as? [String: Any],
              let token = tokens["access_token"] as? String, !token.isEmpty else { return nil }
        if let mode = auth["auth_mode"] as? String, mode.lowercased() != "chatgpt" { return nil }
        return Credentials(accessToken: token, accountID: tokens["account_id"] as? String)
    }

    static var isAvailable: Bool {
        !UserDefaults.standard.bool(forKey: disabledKey) && credentials() != nil
    }

    func decide(systemPrompt: String, prompt: String, images: [(data: Data, label: String)]) async throws -> String {
        try await decide(systemPrompt: systemPrompt, prompt: prompt, images: images, onPartialReply: { _ in })
    }

    func decide(
        systemPrompt: String, prompt: String, images: [(data: Data, label: String)],
        onPartialReply: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> String {
        if !useFallback, let credentials = Self.credentials() {
            let received = ReceivedFlag()
            do {
                return try await stream(credentials: credentials, systemPrompt: systemPrompt, prompt: prompt, images: images) { partial in
                    received.value = true
                    onPartialReply(partial)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Text already handed out can't be taken back; only a reply
                // that never started moves to the fallback.
                if received.value { throw error }
                HeyMateLog.log("🚗 Drive: fast model unavailable (\(error.localizedDescription)); using the mate's model")
                useFallback = true
            }
        }
        return try await fallback.decide(systemPrompt: systemPrompt, prompt: prompt, images: images, onPartialReply: onPartialReply)
    }

    nonisolated static func requestBody(systemPrompt: String, prompt: String, images: [(data: Data, label: String)],
                                        effort: String = "low") -> [String: Any] {
        var content: [[String: Any]] = [["type": "input_text", "text": prompt]]
        for image in images {
            let mime = image.data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
            content.append(["type": "input_text", "text": image.label])
            content.append(["type": "input_image", "image_url": "data:\(mime);base64,\(image.data.base64EncodedString())"])
        }
        return [
            "model": model,
            "instructions": systemPrompt,
            "input": [["role": "user", "content": content]],
            "stream": true,
            "store": false,
            "reasoning": ["effort": effort],
        ]
    }

    private final class ReceivedFlag { var value = false }

    struct ServiceError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func stream(
        credentials: Credentials, systemPrompt: String, prompt: String, images: [(data: Data, label: String)],
        onPartialReply: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        try await Self.streamReply(credentials: credentials, systemPrompt: systemPrompt, prompt: prompt, images: images,
                                   onPartialReply: onPartialReply)
    }

    /// One streamed reply from the fast model. Also used by Talk's pointing lane.
    static func streamReply(
        credentials: Credentials, systemPrompt: String, prompt: String, images: [(data: Data, label: String)],
        effort: String = "low", timeout: TimeInterval = 30,
        onPartialReply: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        if let account = credentials.accountID { request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("responses=experimental", forHTTPHeaderField: "OpenAI-Beta")
        request.setValue("codex_cli_rs", forHTTPHeaderField: "originator")
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.requestBody(systemPrompt: systemPrompt, prompt: prompt, images: images, effort: effort))

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError(message: "no response") }
        guard http.statusCode == 200 else { throw ServiceError(message: "HTTP \(http.statusCode)") }
        var text = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let event = Self.event(fromSSELine: line) else { continue }
            switch event {
            case .delta(let piece):
                text += piece
                onPartialReply(text)
            case .completed:
                return text
            case .failed(let message):
                throw ServiceError(message: message)
            }
        }
        guard !text.isEmpty else { throw ServiceError(message: "the reply ended empty") }
        return text
    }

    enum Event: Equatable {
        case delta(String)
        case completed
        case failed(String)
    }

    /// One server-sent event line of the Responses stream.
    nonisolated static func event(fromSSELine line: String) -> Event? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "response.output_text.delta":
            return (object["delta"] as? String).map(Event.delta)
        case "response.completed":
            return .completed
        case "response.failed", "error":
            let error = (object["response"] as? [String: Any])?["error"] as? [String: Any] ?? object["error"] as? [String: Any]
            return .failed(error?["message"] as? String ?? "the model reported an error")
        default:
            return nil
        }
    }
}

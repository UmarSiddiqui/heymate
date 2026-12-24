import Foundation

/// A fixed metadata read for Today. No model-supplied endpoint, parameters, or account.
nonisolated enum MateHeartbeatGoogleCalendar {
    static let toolkitSlug = "googlecalendar"

    typealias Account = MateHeartbeatGoogleProxy.Account
    typealias Transport = MateHeartbeatGoogleProxy.Transport

    static func eventLines(
        for account: Account,
        now: Date,
        calendar: Calendar,
        transport: Transport = MateHeartbeatGoogleProxy.send
    ) async -> [String]? {
        guard let end = calendar.date(byAdding: .day, value: MateHeartbeatContext.calendarDays, to: calendar.startOfDay(for: now)) else { return nil }
        let format = ISO8601DateFormatter()
        let query = [
            "timeMin": format.string(from: now),
            "timeMax": format.string(from: end),
            "timeZone": calendar.timeZone.identifier,
            "maxResults": String(MateHeartbeatContext.listLimit),
            "singleEvents": "true",
            "orderBy": "startTime",
            "showDeleted": "false",
            "fields": "items(summary,status,start(date,dateTime),end(date,dateTime))",
        ]
        guard let events = await MateHeartbeatGoogleProxy.read(Events.self, for: account,
            endpoint: "https://www.googleapis.com/calendar/v3/calendars/primary/events",
            query: query, transport: transport) else { return nil }

        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.calendar = calendar
        time.timeZone = calendar.timeZone
        time.dateFormat = "HH:mm"
        let dayFormat = DateFormatter()
        dayFormat.locale = time.locale
        dayFormat.calendar = calendar
        dayFormat.timeZone = calendar.timeZone
        dayFormat.dateFormat = "yyyy-MM-dd"
        let timestamp = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        let lines = (events.items ?? []).prefix(MateHeartbeatContext.listLimit).compactMap { event -> String? in
            guard event.status != "cancelled",
                  let title = event.summary.map({ MateHeartbeatText.oneLine($0, limit: 140) }), !title.isEmpty else { return nil }
            if let day = event.start?.date, event.end?.date != nil {
                let start = dayFormat.date(from: day) ?? now
                return MateHeartbeatContext.dayPrefix(start, now: now, calendar: calendar) + "All day · \(title)"
            }
            guard let rawStart = event.start?.dateTime, let rawEnd = event.end?.dateTime,
                  let start = timestamp.date(from: rawStart) ?? fractional.date(from: rawStart), start < end,
                  let finish = timestamp.date(from: rawEnd) ?? fractional.date(from: rawEnd), finish > now else { return nil }
            return MateHeartbeatContext.dayPrefix(start, now: now, calendar: calendar) + "\(time.string(from: start)) · \(title)"
        }
        return lines
    }

    private struct Events: Decodable {
        // Google can omit items for an empty field-masked list.
        var items: [Event]?
    }

    private struct Event: Decodable {
        struct Time: Decodable {
            var date: String?
            var dateTime: String?
        }

        var summary: String?
        var status: String?
        var start: Time?
        var end: Time?
    }
}

/// Sends a read for a known Google source through the already selected connection.
nonisolated enum MateHeartbeatGoogleProxy {
    struct Account: Equatable, Sendable {
        let id: String
        let connectedAt: Date
        let userID: String
        let apiKey: String
    }

    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static func read<Payload: Decodable>(
        _ type: Payload.Type, for account: Account, endpoint: String, query: [String: String], transport: Transport
    ) async -> Payload? {
        guard !account.id.isEmpty, !account.userID.isEmpty, !account.apiKey.isEmpty,
              let request = try? request(for: account, endpoint: endpoint, query: query),
              let (data, response) = try? await transport(request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= 64 * 1024,
              let result = try? JSONDecoder().decode(ProxyResult<Payload>.self, from: data),
              result.status == 200 else { return nil }
        return result.data
    }

    private static func request(for account: Account, endpoint: String, query: [String: String]) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://backend.composio.dev/api/v3/tools/execute/proxy")!, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue(account.apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "connected_account_id": account.id,
            "user_id": account.userID,
            "endpoint": endpoint,
            "method": "GET",
            "parameters": query.map { ["name": $0.key, "value": $0.value, "type": "query"] },
        ])
        return request
    }

    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = request.timeoutInterval
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }

    private struct ProxyResult<Payload: Decodable>: Decodable {
        var status: Int
        var data: Payload
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}

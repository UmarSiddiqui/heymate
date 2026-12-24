import Foundation
import Testing
@testable import HeyMate

struct MateHeartbeatGoogleCalendarTests {
    private let account = MateHeartbeatGoogleCalendar.Account(
        id: "ca_work", connectedAt: .distantPast, userID: "fixture-user", apiKey: "fixture-key"
    )

    private func timing() throws -> (Date, Calendar) {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-29T01:30:00Z"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Australia/Perth"))
        return (now, calendar)
    }

    @Test func selectedAccountAndFieldMaskLimitTheReadToThreeDays() async throws {
        let (now, calendar) = try timing()
        let lines = await MateHeartbeatGoogleCalendar.eventLines(for: account, now: now, calendar: calendar) { request in
            let url = try #require(request.url)
            #expect(url.absoluteString == "https://backend.composio.dev/api/v3/tools/execute/proxy")
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "fixture-key")
            let bodyData = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            #expect(body["connected_account_id"] as? String == "ca_work")
            #expect(body["user_id"] as? String == "fixture-user")
            #expect(body["method"] as? String == "GET")
            #expect(body["endpoint"] as? String == "https://www.googleapis.com/calendar/v3/calendars/primary/events")
            let parameters = try #require(body["parameters"] as? [[String: String]])
            #expect(parameters.allSatisfy { $0["type"] == "query" })
            let values = Dictionary(uniqueKeysWithValues: parameters.compactMap { parameter in
                parameter["name"].flatMap { name in parameter["value"].map { (name, $0) } }
            })
            #expect(values["timeMin"] == "2026-11-29T01:30:00Z")
            #expect(values["timeMax"] == "2026-12-01T16:00:00Z")
            #expect(values["timeZone"] == "Australia/Perth")
            #expect(values["maxResults"] == "10")
            #expect(values["fields"] == "items(summary,status,start(date,dateTime),end(date,dateTime))")
            let json = """
            {"status":200,"data":{"items":[
              {"summary":"All-day planning","start":{"date":"2026-11-29"},"end":{"date":"2026-11-30"}},
              {"summary":"Prep meeting","description":"SECRET NOTES","attendees":[{"email":"private@example.test"}],
               "start":{"dateTime":"2026-11-29T10:00:00.123+08:00"},"end":{"dateTime":"2026-11-29T10:30:00+08:00"}},
              {"summary":"Cancelled","status":"cancelled"},
              {"summary":"Finished","start":{"dateTime":"2026-11-29T07:00:00+08:00"},"end":{"dateTime":"2026-11-29T08:00:00+08:00"}},
              {"summary":"Tomorrow","start":{"dateTime":"2026-11-30T00:00:00+08:00"},"end":{"dateTime":"2026-11-30T01:00:00+08:00"}}
            ]}}
            """
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(json.utf8), response)
        }
        #expect(lines == ["All day · All-day planning", "10:00 · Prep meeting", "Tomorrow 00:00 · Tomorrow"])
        let prompt = MateHeartbeatContext.render(.init(mateName: "Planner", job: "", soul: "", googleCalendarToday: lines, now: now))
        #expect(prompt.contains("Today's Google Calendar"))
        #expect(prompt.contains("10:00 · Prep meeting"))
        #expect(!prompt.contains("SECRET NOTES"))
        #expect(!prompt.contains("private@example.test"))
    }

    @Test(arguments: [200, 403, 429])
    func upstreamErrorKeepsCalendarSectionOutOfContext(status: Int) async throws {
        let (now, calendar) = try timing()
        let lines = await MateHeartbeatGoogleCalendar.eventLines(for: account, now: now, calendar: calendar) { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(#"{"status":\#(status),"data":{}}"#.utf8), response)
        }
        #expect(lines == (status == 200 ? [] : nil))
    }
}

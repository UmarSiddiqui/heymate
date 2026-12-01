import Foundation
import Testing
@testable import HeyMate

struct MateHeartbeatGoogleTasksTests {
    private let account = MateHeartbeatGoogleProxy.Account(
        id: "ca_personal", connectedAt: .distantPast, userID: "fixture-user", apiKey: "fixture-key"
    )

    @Test func fallsBackToDueDefaultListMetadataUsingTheLocalDay() async throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-29T18:30:00Z"))
        let timeZone = try #require(TimeZone(identifier: "Australia/Perth"))
        let result = await MateHeartbeatGoogleTasks.read(for: account, now: now, timeZone: timeZone) { request in
            let url = try #require(request.url)
            #expect(url.absoluteString == "https://backend.composio.dev/api/v3/tools/execute/proxy")
            #expect(request.httpMethod == "POST")
            let data = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(body["connected_account_id"] as? String == "ca_personal")
            if body["endpoint"] as? String == "https://tasks.googleapis.com/tasks/v1/users/@me/lists" {
                return try proxyResponse(url, status: 503, data: "{}")
            }
            #expect(body["endpoint"] as? String == "https://tasks.googleapis.com/tasks/v1/lists/@default/tasks")
            #expect(body["method"] as? String == "GET")
            let parameters = try #require(body["parameters"] as? [[String: String]])
            let query = Dictionary(uniqueKeysWithValues: parameters.compactMap { item in
                item["name"].flatMap { name in item["value"].map { (name, $0) } }
            })
            #expect(query["dueMin"] == "2026-11-22T23:59:59Z")
            #expect(query["dueMax"] == "2026-12-01T00:00:00Z")
            #expect(query["fields"] == "nextPageToken,items(title,due,status,deleted,hidden)")
            #expect(["showCompleted", "showDeleted", "showHidden"].allSatisfy { query[$0] == "false" })
            let json = """
            {"status":200,"data":{"items":[
              {"title":"Recent follow-up","status":"needsAction","due":"2026-11-29T00:00:00Z"},
              {"title":"Prepare handout","status":"needsAction","due":"2026-11-30T00:00:00.000Z","notes":"PRIVATE DETAIL","webViewLink":"https://private.example"},
              {"title":"Exactly a week old","status":"needsAction","due":"2026-11-23T00:00:00Z"},
              {"title":"Completed","status":"completed","due":"2026-11-30T00:00:00Z"},
              {"title":"Deleted","status":"needsAction","deleted":true,"due":"2026-11-30T00:00:00Z"},
              {"title":"Hidden","status":"needsAction","hidden":true,"due":"2026-11-30T00:00:00Z"},
              {"title":"Tomorrow","status":"needsAction","due":"2026-12-01T00:00:00Z"},
              {"title":"Too old","status":"needsAction","due":"2026-11-22T00:00:00Z"},
              {"title":"Undated","status":"needsAction"},
              {"title":"Malformed","status":"needsAction","due":"2026-11-30 bad date"}
            ]}}
            """
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(json.utf8), response)
        }
        #expect(result?.lines == [
            "Due today · 2026-11-30 · Prepare handout",
            "Overdue · 2026-11-29 · Recent follow-up",
            "Overdue · 2026-11-23 · Exactly a week old",
        ])
        #expect(result?.isPartial == true)
        let context = MateHeartbeatContext.render(.init(mateName: "Planner", job: "", soul: "", googleTasksDue: result, now: now))
        #expect(context.contains("Google Tasks (list names, titles and due dates only)"))
        #expect(context.contains("Coverage is limited"))
        #expect(context.contains("Prepare handout"))
        #expect(!context.contains("PRIVATE DETAIL"))
        #expect(!context.contains("private.example"))
    }

    @Test func combinesNamedListsAndKeepsCoverageWhenAListCannotBeRead() async throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let links = GoogleTaskFixtureRequests()
        let result = await MateHeartbeatGoogleTasks.read(for: account, now: now, timeZone: .gmt) { request in
            let url = try #require(request.url)
            let payload = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
            let endpoint = try #require(body["endpoint"] as? String)
            let parameters = try #require(body["parameters"] as? [[String: String]])
            #expect(body["connected_account_id"] as? String == "ca_personal")
            #expect(body["method"] as? String == "GET")
            await links.record(endpoint)
            if endpoint.hasSuffix("/users/@me/lists") {
                #expect(parameters.contains(["name": "maxResults", "type": "query", "value": "6"]))
                #expect(parameters.contains(["name": "fields", "type": "query", "value": "nextPageToken,items(id,title)"]))
                return try proxyResponse(url, status: 200, data: """
                {"nextPageToken":"more","items":[{"id":"home","title":"Home"},{"id":"launch","title":"Launch"},
                   {"id":"gone","title":"Unavailable"},{"id":"../invalid","title":"Invalid"},
                   {"id":"trailing-newline\\n","title":"Invalid"}]}
                """)
            }
            let time = ISO8601DateFormatter()
            let day = String(time.string(from: now).prefix(10))
            let yesterday = String(time.string(from: now.addingTimeInterval(-86_400)).prefix(10))
            if endpoint.hasSuffix("/home/tasks") {
                return try proxyResponse(url, status: 200, data: """
                {"items":[{"title":"Prepare handout","due":"\(yesterday)T00:00:00Z","status":"needsAction","notes":"PRIVATE"}]}
                """)
            }
            if endpoint.hasSuffix("/launch/tasks") {
                return try proxyResponse(url, status: 200, data: """
                {"items":[{"title":"Prepare handout","due":"\(day)T00:00:00Z","status":"needsAction"}]}
                """)
            }
            #expect(endpoint.hasSuffix("/gone/tasks"))
            return try proxyResponse(url, status: 404, data: "{}")
        }
        #expect(await links.endpoints.count == 4)
        let timestamp = ISO8601DateFormatter()
        let today = timestamp.string(from: now).prefix(10)
        let yesterday = timestamp.string(from: now.addingTimeInterval(-86_400)).prefix(10)
        #expect(result == .init(lines: ["Due today · \(today) · Launch · Prepare handout",
                                       "Overdue · \(yesterday) · Home · Prepare handout"], isPartial: true))
    }

    @Test func capsBothListReadsAndTaskEvidence() async throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let requests = GoogleTaskFixtureRequests()
        let result = await MateHeartbeatGoogleTasks.read(for: account, now: now, timeZone: .gmt) { request in
            let url = try #require(request.url)
            let payload = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
            let endpoint = try #require(body["endpoint"] as? String)
            await requests.record(endpoint)
            let items: [[String: String]]
            if endpoint.hasSuffix("/users/@me/lists") {
                items = (1...7).map { ["id": "list-\($0)", "title": "List \($0)"] }
            } else {
                let day = ISO8601DateFormatter().string(from: now).prefix(10)
                items = (1...4).map { ["title": "Task \($0)", "due": "\(day)T00:00:00Z", "status": "needsAction"] }
            }
            let data = try JSONSerialization.data(withJSONObject: ["items": items])
            return try proxyResponse(url, status: 200, data: String(decoding: data, as: UTF8.self))
        }
        let endpoints = await requests.endpoints
        #expect(endpoints.count == 7)
        #expect(!endpoints.contains { $0.hasSuffix("/lists/list-7/tasks") })
        #expect(result?.lines.count == 10)
        #expect(result?.isPartial == true)
    }

    @Test(arguments: [200, 403, 429])
    func distinguishesAnEmptyListFromAnUnavailableAccount(status: Int) async throws {
        let result = await MateHeartbeatGoogleTasks.read(for: account, now: .now, timeZone: .gmt) { request in
            let url = try #require(request.url)
            return try proxyResponse(url, status: status, data: "{}")
        }
        #expect(result == (status == 200 ? .init(lines: [], isPartial: false) : nil))
    }
}

private actor GoogleTaskFixtureRequests {
    private(set) var endpoints: [String] = []

    func record(_ endpoint: String) {
        endpoints.append(endpoint)
    }
}

private nonisolated func proxyResponse(_ url: URL, status: Int, data: String) throws -> (Data, URLResponse) {
    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data("{\"status\":\(status),\"data\":\(data)}".utf8), response)
}

import Foundation
import Testing
@testable import HeyMate

struct MateHeartbeatGmailTests {
    private static let endpoint = "https://gmail.googleapis.com/gmail/v1/users/me/messages"
    private let account = MateHeartbeatGoogleProxy.Account(
        id: "ca_work", connectedAt: .distantPast, userID: "fixture-user", apiKey: "fixture-key"
    )

    @Test func readsOnlyUnreadInboxSubjectsFromTheSelectedAccount() async throws {
        let requests = Requests()
        let subjects = await MateHeartbeatGmail.subjectLines(for: account) { request in
            let requestData = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: requestData) as? [String: Any])
            let endpoint = try #require(body["endpoint"] as? String)
            let parameters = try #require(body["parameters"] as? [[String: String]])
            let query = Dictionary(uniqueKeysWithValues: parameters.compactMap { parameter in
                parameter["name"].flatMap { name in parameter["value"].map { (name, $0) } }
            })
            #expect(body["connected_account_id"] as? String == "ca_work")
            #expect(body["method"] as? String == "GET")
            await requests.add(endpoint)
            let data: String
            if endpoint == Self.endpoint {
                #expect(query == ["q": "in:inbox is:unread newer_than:14d -category:promotions -category:social -category:forums",
                                   "maxResults": "20", "fields": "messages(id,threadId)"])
                data = """
                {"messages":[{"id":"newest","threadId":"release"},{"id":"duplicate","threadId":"release"},
                  {"id":"archived"},{"id":"now-read"},{"id":"older"},{"id":"../invalid"},{"id":"unavailable"}]}
                """
            } else {
                #expect(query == ["format": "metadata", "metadataHeaders": "Subject", "fields": "labelIds,payload(headers(name,value))"])
                switch endpoint {
                case Self.endpoint + "/newest":
                    try await Task.sleep(for: .milliseconds(30))
                    data = #"{"labelIds":["INBOX","UNREAD"],"snippet":"PRIVATE SNIPPET","payload":{"headers":[{"name":"From","value":"PRIVATE SENDER"},{"name":"subject","value":"Release prep\nthis week"}],"body":{"data":"PRIVATE BODY"}}}"#
                case Self.endpoint + "/archived":
                    data = #"{"labelIds":["UNREAD"],"payload":{"headers":[{"name":"Subject","value":"Archived subject"}]}}"#
                case Self.endpoint + "/now-read":
                    data = #"{"labelIds":["INBOX"],"payload":{"headers":[{"name":"Subject","value":"Read subject"}]}}"#
                case Self.endpoint + "/older":
                    data = #"{"labelIds":["INBOX","UNREAD"],"payload":{"headers":[{"name":"Subject","value":"Review checklist"}]}}"#
                case Self.endpoint + "/unavailable":
                    return try response(request, status: 404, data: "{}")
                default:
                    Issue.record("Unexpected Gmail metadata endpoint")
                    return try response(request, status: 400, data: "{}")
                }
            }
            return try response(request, status: 200, data: data)
        }
        #expect(await requests.endpoints.count == 6)
        #expect(subjects == ["Release prep this week", "Review checklist"])
        let context = MateHeartbeatContext.render(.init(mateName: "Planner", job: "", soul: "", unreadGmailSubjects: subjects, now: .now))
        #expect(context.contains("Unread Gmail inbox (subjects only;"))
        #expect(context.contains("Release prep this week"))
        #expect(!context.contains("PRIVATE"))
        #expect(!context.contains("Archived subject"))
        #expect(!context.contains("Read subject"))
    }

    @Test func gmailCategoriesDecideWhatIsWorthAnIdea() {
        let person = ["INBOX", "UNREAD", "CATEGORY_PERSONAL"], notice = ["INBOX", "UNREAD", "CATEGORY_UPDATES"]
        #expect(MateHeartbeatGmail.line(subject: "Lunch on Friday?", labels: person) == "Lunch on Friday?")
        #expect(MateHeartbeatGmail.line(subject: "Perth Scorchers, plus many more!", labels: ["INBOX", "CATEGORY_PROMOTIONS"]) == nil)
        #expect(MateHeartbeatGmail.line(subject: "Important updates to our privacy policy", labels: notice) == nil)
        #expect(MateHeartbeatGmail.line(subject: "Your Copilot experience is changing", labels: notice) == nil)
        #expect(MateHeartbeatGmail.line(subject: "Old Dashboard is going away on January 15", labels: notice)
            == "Automated notice · Old Dashboard is going away on January 15")
        #expect(MateHeartbeatGmail.line(subject: "Your payment failed", labels: notice) != nil)
    }

    @Test(arguments: [200, 403, 429])
    func distinguishesAnEmptyInboxFromAnUnavailableAccount(status: Int) async throws {
        let result = await MateHeartbeatGmail.subjectLines(for: account) { request in
            try response(request, status: status, data: "{}")
        }
        #expect(result == (status == 200 ? [] : nil))
    }
}

private actor Requests {
    private(set) var endpoints: [String] = []

    func add(_ endpoint: String) {
        endpoints.append(endpoint)
    }
}

private nonisolated func response(_ request: URLRequest, status: Int, data: String) throws -> (Data, URLResponse) {
    let url = try #require(request.url)
    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data("{\"status\":\(status),\"data\":\(data)}".utf8), response)
}

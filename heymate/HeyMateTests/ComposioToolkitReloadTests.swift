import Foundation
import Testing
@testable import HeyMate

@MainActor
struct ComposioToolkitReloadTests {
    private final class Counter: @unchecked Sendable {
        var requests = 0
    }

    private static let page = """
    {"items":[{"slug":"gmail","name":"Gmail","composio_managed_auth_schemes":["OAUTH2"]},
              {"slug":"slack","name":"Slack","composio_managed_auth_schemes":["OAUTH2"]}]}
    """.data(using: .utf8)!

    @Test func savingAKeyShowsTheAppsWithoutWaitingForTheToolServer() async {
        let counter = Counter()
        let directory = ComposioToolkitDirectory(transport: { request in
            counter.requests += 1
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Self.page, response)
        })

        // Before a key there is nothing to list.
        await directory.loadDefaultPage(apiKey: nil)
        #expect(directory.toolkits.isEmpty)

        await directory.reload(apiKey: "key-one")
        #expect(directory.toolkits.map(\.slug) == ["gmail", "slack"])
        #expect(directory.loadFailureMessage == nil)

        // A fresh page is cached, but a new key always fetches again.
        await directory.loadDefaultPage(apiKey: "key-one")
        #expect(counter.requests == 1)
        await directory.reload(apiKey: "key-two")
        #expect(counter.requests == 2)
    }
}

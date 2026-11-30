import Foundation

/// Reads due task metadata from a bounded set of lists in the selected account.
nonisolated enum MateHeartbeatGoogleTasks {
    static let toolkitSlug = "googletasks"
    private static let endpoint = "https://tasks.googleapis.com/tasks/v1"
    private static let listsPerCheck = 6
    private static let tasksPerList = 100

    struct Reading: Equatable, Sendable {
        let lines: [String]
        let isPartial: Bool
    }

    static func read(
        for account: MateHeartbeatGoogleProxy.Account,
        now: Date,
        timeZone: TimeZone,
        transport: @escaping MateHeartbeatGoogleProxy.Transport = { try await MateHeartbeatGoogleProxy.send($0) }
    ) async -> Reading? {
        // Tasks' due value is a calendar day. Keep the person's day even when
        // its midnight, converted to UTC, falls on a different date.
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        guard let today = utc.date(from: local.dateComponents([.year, .month, .day], from: now)),
              let firstOverdue = utc.date(byAdding: .day, value: -7, to: today),
              let tomorrow = utc.date(byAdding: .day, value: 1, to: today) else { return nil }

        let timestamp = ISO8601DateFormatter()
        let query = [
            "dueMin": timestamp.string(from: firstOverdue.addingTimeInterval(-1)),
            "dueMax": timestamp.string(from: tomorrow),
            "maxResults": String(tasksPerList),
            "showCompleted": "false",
            "showDeleted": "false",
            "showHidden": "false",
            "fields": "nextPageToken,items(title,due,status,deleted,hidden)",
        ]
        let catalog = await MateHeartbeatGoogleProxy.read(ListCatalog.self, for: account, endpoint: "\(endpoint)/users/@me/lists", query: [
            "maxResults": String(listsPerCheck),
            "fields": "nextPageToken,items(id,title)",
        ], transport: transport)
        guard !Task.isCancelled else { return nil }
        let returnedLists = catalog?.items ?? []
        var seen = Set<String>()
        let listed = returnedLists.prefix(listsPerCheck).filter { list in
            !list.id.isEmpty && list.id.utf8.count <= 256
                && list.id.range(of: #"\A[A-Za-z0-9_=-]+\z"#, options: .regularExpression) != nil
                && seen.insert(list.id).inserted
        }
        let usesDefault = catalog == nil || (listed.isEmpty && !returnedLists.isEmpty)
        let lists = usesDefault ? [ListReference(id: "@default", title: nil)] : listed
        let responses = await withTaskGroup(of: (Int, TaskList?).self) { group in
            for (index, list) in lists.enumerated() {
                group.addTask {
                    let page = await MateHeartbeatGoogleProxy.read(TaskList.self, for: account,
                        endpoint: "\(endpoint)/lists/\(list.id)/tasks", query: query, transport: transport)
                    return (index, page)
                }
            }
            var results: [(Int, TaskList)] = []
            for await (index, page) in group {
                if let page { results.append((index, page)) }
            }
            return results.sorted { $0.0 < $1.0 }
        }
        guard !Task.isCancelled, lists.isEmpty || !responses.isEmpty else { return nil }
        let isPartial = usesDefault || listed.count < returnedLists.count || catalog?.nextPageToken?.isEmpty == false
            || responses.count < lists.count || responses.contains {
                $0.1.nextPageToken?.isEmpty == false || ($0.1.items?.count ?? 0) > tasksPerList
            }

        let dayFormat = DateFormatter()
        dayFormat.locale = Locale(identifier: "en_US_POSIX")
        dayFormat.calendar = utc
        dayFormat.timeZone = utc.timeZone
        dayFormat.dateFormat = "yyyy-MM-dd"
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        let eligible = responses.flatMap { index, page in
            let listName = lists[index].title.map { MateHeartbeatText.oneLine($0, limit: 42) }
            return (page.items ?? []).prefix(tasksPerList).compactMap { task -> (day: Date, title: String)? in
                guard task.status == "needsAction", task.deleted != true, task.hidden != true,
                      let rawDue = task.due, timestamp.date(from: rawDue) != nil || fractional.date(from: rawDue) != nil,
                      let day = dayFormat.date(from: String(rawDue.prefix(10))), (firstOverdue..<tomorrow).contains(day),
                      let title = task.title.map({ MateHeartbeatText.oneLine($0, limit: 120) }), !title.isEmpty else { return nil }
                return (day, [listName, title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
            }
        }
        let lines = eligible.sorted { $0.day > $1.day }.prefix(MateHeartbeatContext.listLimit).map { task in
            let label = task.day == today ? "Due today" : "Overdue"
            return "\(label) · \(dayFormat.string(from: task.day)) · \(task.title)"
        }
        return Reading(lines: lines, isPartial: isPartial || eligible.count > MateHeartbeatContext.listLimit)
    }

    private struct ListCatalog: Decodable {
        let items: [ListReference]?
        let nextPageToken: String?
    }

    private struct ListReference: Decodable {
        let id: String
        let title: String?
    }

    private struct TaskList: Decodable, Sendable {
        let items: [TaskItem]?
        let nextPageToken: String?
    }

    private struct TaskItem: Decodable, Sendable {
        let title: String?
        let due: String?
        let status: String?
        let deleted: Bool?
        let hidden: Bool?
    }
}

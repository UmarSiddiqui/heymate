import Foundation
import Testing
@testable import HeyMate

struct MateHeartbeatProjectsTests {
    private let now = Date()

    private func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("heymate-projects-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func aLogNamesItsFolder() {
        #expect(MateHeartbeatProjects.sessionFolder(inLog: #"{"type":"user","cwd":"/Users/x/My \"App\"","text":"hi"}"#) == "/Users/x/My \"App\"")
        #expect(MateHeartbeatProjects.sessionFolder(inLog: #"{"payload":{"cwd":"\/Users\/x\/app","instructions":"cut of"#) == "/Users/x/app")
        #expect(MateHeartbeatProjects.sessionFolder(inLog: "no folder here") == nil)
    }

    @Test func sessionsAreCountedPerProjectAndOldOnesAreNot() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let project = home.appendingPathComponent("Work/Shop")
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("web"), withIntermediateDirectories: true)
        let logs = home.appendingPathComponent(".claude/projects")
        try write("{\"cwd\":\"\(project.path)\"}", to: logs.appendingPathComponent("a/1.jsonl"))
        try write("{\"cwd\":\"\(project.path)/web\"}", to: logs.appendingPathComponent("a/2.jsonl"))
        try write("{\"cwd\":\"\(project.path)/.claude/worktrees/fix\"}", to: logs.appendingPathComponent("b/3.jsonl"))
        try write("{\"cwd\":\"\(home.path)\"}", to: logs.appendingPathComponent("c/4.jsonl"))
        let old = logs.appendingPathComponent("a/5.jsonl")
        try write("{\"cwd\":\"\(project.path)\"}", to: old)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-9 * 86_400)], ofItemAtPath: old.path)

        let folders = MateHeartbeatProjects.sessionFolders(home: home, now: now)
        #expect(folders.count == 4)
        let roots = folders.compactMap { MateHeartbeatProjects.projectRoot($0.0, home: home) }
        #expect(roots == Array(repeating: project.path, count: 3))
    }

    @Test func privatePlacesAreNeverProjectsOrRead() {
        let home = URL(fileURLWithPath: "/Users/x")
        for folder in ["/", "/Users/x", "/Users/x/Library/Application Support/heymate/work", "/private/tmp/job", "/tmp/job",
                       "/Users/x/.codex/work", "/Users/x/Downloads"] {
            #expect(MateHeartbeatProjects.projectRoot(folder, home: home) == nil, "\(folder)")
        }
        for folder in ["/Users/x/Documents/App", "/Users/x/Desktop", "/Users/x/Downloads/app", "/Volumes/Disk/app"] {
            #expect(MateHeartbeatProjects.isProtected(folder, home: home), "\(folder)")
        }
        #expect(!MateHeartbeatProjects.isProtected("/Users/x/Projects/Documents", home: home))
        // Named from its log, but never opened.
        #expect(MateHeartbeatProjects.projectRoot("/Users/x/Documents/App", home: home) == "/Users/x/Documents/App")
    }

    @Test func excerptKeepsTheStartAndWhatIsStillOpen() {
        let filler = (1...60).map { "Finished item number \($0) with a sentence about how it was done and checked." }
        let note = (["# Launch plan", "Status: draft"] + filler
            + ["- [ ] [Pick a price](#price)", "- [x] Record the demo", "Blocked: waiting for the App Store review",
               "api key = sk-ant-abc123def456"]).joined(separator: "\n")
        let text = MateHeartbeatProjects.excerpt(of: note, limit: 900)
        #expect(text.hasPrefix("# Launch plan\nStatus: draft"))
        #expect(text.contains("- [ ] Pick a price"))
        #expect(!text.contains("Record the demo"))
        #expect(!text.contains("sk-ant"))
        #expect(text.count < 960)
        let blocked = text.range(of: "Blocked: waiting"), open = text.range(of: "Pick a price")
        #expect(blocked != nil && open != nil && blocked!.lowerBound < open!.lowerBound)
        #expect(MateHeartbeatProjects.excerpt(of: "Short note\n\nTwo lines") == "Short note\nTwo lines")
    }

    @Test func onlyWorkingNotesAreRead() {
        let root = "/Users/x/App"
        for note in ["docs/PLAN.md", "marketing/show-hn-draft.md", "ideas.md"] {
            #expect(MateHeartbeatProjects.isWorkingNote(root + "/" + note, in: root), "\(note)")
        }
        for note in ["README.md", "AGENTS.md", "docs/qa/run/checks.txt", "output/report.md", "docs/PLAN_ARCHIVE.md", "node_modules/a/notes.md"] {
            #expect(!MateHeartbeatProjects.isWorkingNote(root + "/" + note, in: root), "\(note)")
        }
    }

    @Test func aFolderFullOfDraftsIsOneLine() {
        let posts = (1...9).map { "posts/gift-\($0).md" }
        #expect(MateHeartbeatProjects.grouped(["notes.md"] + posts) == ["notes.md", "9 files in posts (gift-1.md, gift-2.md, gift-3.md…)"])
    }

    @Test func documentsAreNamesOnlyAndSkipProjects() {
        let home = URL(fileURLWithPath: "/Users/x")
        let lines = MateHeartbeatProjects.documentLines([
            ("/Users/x/Downloads/Lease 2027.pdf", now.addingTimeInterval(-60)),
            ("/Users/x/Documents/Budget.xlsx", now),
            ("/Users/x/App/PLAN.md", now),
            ("/Users/x/Library/Caches/a.pdf", now),
            ("/Users/x/Desktop/shot.png", now),
        ], home: home, outside: ["/Users/x/App"])
        #expect(lines == ["Budget.xlsx (in Documents)", "Lease 2027.pdf (in Downloads)"])
    }

    @Test func contextNamesProjectsNotesAndDocuments() {
        var inputs = MateHeartbeatContext.Inputs(mateName: "HeyMate", job: "", soul: "", now: now)
        #expect(!MateHeartbeatContext.render(inputs).contains("working on this week"))
        inputs.recentWork = .init(projects: [
            .init(name: "Shop", path: "/Users/x/Shop", sessions: 3, lastWorked: now, branch: "main", uncommitted: 4,
                  commits: ["Add gift cards (22 Dec)"], drafts: ["launch.md"],
                  notes: [.init(path: "/Users/x/Shop/launch.md", modified: now, excerpt: "Not posted yet")]),
        ], documents: ["Lease 2027.pdf (in Downloads)"])
        let text = MateHeartbeatContext.render(inputs)
        #expect(text.contains("- Shop, /Users/x/Shop: 3 coding sessions this week, working in it right now; branch main; 4 files not committed"))
        #expect(text.contains("Done lately: Add gift cards (22 Dec)"))
        #expect(text.contains("Not posted yet"))
        #expect(text.contains("Lease 2027.pdf (in Downloads)"))
    }
}

struct MateHeartbeatRankingTests {
    private func draft(_ title: String, score: Int?, project: String? = nil) -> MateHeartbeatParser.Draft {
        MateHeartbeatParser.Draft(title: title, whyNow: "w", prompt: "p", needsApproval: nil, score: score, project: project)
    }

    @Test func weakIdeasNeverReachThePersonAndTheBestComesFirst() {
        let hand = [draft("Seven", score: 7), draft("Five", score: 5), draft("Nine", score: 9), draft("Unscored", score: nil)]
        #expect(MateHeartbeatRanking.strong(hand).map(\.title) == ["Nine", "Seven", "Unscored"])
    }

    @Test func oneProjectGetsTwoCards() {
        let hand = ["Write the store listing", "Recruit three playtesters", "Compare ad networks"].map { draft($0, score: 8, project: "Momo Tycoon") }
            + [draft("Pick the Ha Long cruise", score: 7, project: "Vietnam trip")]
        #expect(MateHeartbeatVariety.select(hand, open: [], limit: 6).map(\.title)
            == ["Write the store listing", "Recruit three playtesters", "Pick the Ha Long cruise"])
    }

    @Test func aRefreshKeepsOnlyStrongUnansweredIdeas() {
        func proposal(_ score: Int?) -> MateHeartbeatProposal {
            MateHeartbeatProposal(id: UUID(), title: "t", whyNow: "w", prompt: "p", needsApproval: nil,
                                  createdAt: .now, expiresAt: .distantFuture, score: score)
        }
        #expect(MateHeartbeatRanking.isReplaced(proposal(nil)) && MateHeartbeatRanking.isReplaced(proposal(7)))
        #expect(!MateHeartbeatRanking.isReplaced(proposal(8)))
    }

    @Test func reasonScoreAndDueDateAreReadAndBadOnesLeftOut() throws {
        let reply = """
        {"proposals": [
          {"title": "I'll pick the build", "why_now": "w", "prompt": "p", "kind": "deadline", "due": "2027-01-01", "score": 9, "project": "Momo Tycoon"},
          {"title": "I'll write the post", "why_now": "w", "prompt": "p", "kind": "whatever", "due": "2027-02-31", "score": 40},
          {"title": "Broken", "prompt": "no reason given"}
        ]}
        """
        let drafts = try #require(MateHeartbeatParser.parse(reply))
        #expect(drafts.count == 2)
        #expect(drafts[0].reason == .deadline && drafts[0].score == 9 && drafts[0].project == "Momo Tycoon")
        #expect(drafts[0].due == MateHeartbeatParser.day("2027-01-01"))
        #expect(drafts[1].reason == nil && drafts[1].due == nil && drafts[1].score == nil)
    }

    @Test func cardsSayWhyNow() throws {
        let now = try #require(MateHeartbeatParser.day("2026-12-23"))
        func label(_ reason: MateHeartbeatReason?, due: String? = nil) -> String? {
            var proposal = MateHeartbeatProposal(id: UUID(), title: "t", whyNow: "w", prompt: "p", needsApproval: nil,
                                                 createdAt: now, expiresAt: now)
            proposal.reason = reason
            proposal.due = due.flatMap(MateHeartbeatParser.day)
            return proposal.reasonLabel(now: now, locale: Locale(identifier: "en_AU"))
        }
        #expect(label(.deadline, due: "2027-01-01") == "Due 1 Jan")
        #expect(label(.deadline, due: "2026-12-24") == "Due tomorrow")
        #expect(label(.deadline, due: "2026-12-23") == "Due today")
        #expect(label(.deadline, due: "2026-12-20") == "Overdue")
        #expect(label(.unfinished, due: "2027-01-01") == "Unfinished")
        #expect(label(nil) == nil)
    }
}

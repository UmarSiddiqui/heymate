import Foundation
import Testing
@testable import HeyMate

struct PersonProfileTests {
    private static let sources = PersonProfileSources(
        name: "Sam", memories: ["Building HeyMate, a Mac notch app"], recentAsks: ["Draft the 1.0.106 changelog"],
        integrations: ["Gmail"], mateJobs: ["Ship releases"]
    )

    @Test func parsesTheModelReplyAndCleansIt() throws {
        let reply = """
        Sure:
        {"about": ["Indie Mac developer in Perth", "Indie Mac developer in Perth"],
         "goals": [{"text": "Grow HeyMate to 100 daily users", "status": "active"},
                   {"text": "Launch Momo Tycoon", "status": "someday"}, "Learn Blender"],
         "projects": [{"name": "HeyMate", "detail": "Notch companion, 1.0.106 out", "next": "Show HN post"},
                      {"name": "", "detail": "dropped"}],
         "people": [], "tools": ["Xcode", "my key is sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789"],
         "boundaries": ["Never send email without asking"]}
        """
        let profile = try #require(PersonProfileBuilder.parse(reply))
        #expect(profile.about == ["Indie Mac developer in Perth"])
        #expect(profile.goals.map(\.status) == ["active", "active", "active"])
        #expect(profile.goals.last?.text == "Learn Blender")
        #expect(profile.projects.count == 1 && profile.projects[0].next == "Show HN post")
        #expect(profile.tools == ["Xcode"])
        #expect(PersonProfileBuilder.parse("no profile") == nil)
        #expect(PersonProfileBuilder.parse(#"{"unrelated": 1}"#) == nil)
    }

    @Test func rendersSectionsForAModelTurn() {
        let profile = PersonProfile(
            about: ["Developer"],
            goals: [.init(text: "Grow HeyMate", status: "active"), .init(text: "Old goal", status: "done")],
            projects: [.init(name: "HeyMate", detail: "Notch app", next: "Launch post")]
        )
        let text = profile.rendered()
        #expect(text.contains("## Goals\n- Grow HeyMate\n- Old goal (done)"))
        #expect(text.contains("- HeyMate: Notch app Next: Launch post"))
        #expect(profile.focusLines == ["Grow HeyMate", "HeyMate: Notch app"])
        #expect(profile.rendered(limit: 20).count == 20)
    }

    @Test func rebuildsOnlyWhenSourcesChangeAndNotTooOften() {
        let now = Date()
        var profile = PersonProfile.empty
        #expect(PersonProfileBuilder.isDue(current: profile, sources: Self.sources, now: now))
        profile.sourceSignature = Self.sources.signature
        profile.updatedAt = now
        #expect(!PersonProfileBuilder.isDue(current: profile, sources: Self.sources, now: now))
        var changed = Self.sources
        changed.memories.append("Prefers short answers")
        #expect(!PersonProfileBuilder.isDue(current: profile, sources: changed, now: now.addingTimeInterval(3600)))
        #expect(PersonProfileBuilder.isDue(current: profile, sources: changed, now: now.addingTimeInterval(13 * 3600)))
        #expect(PersonProfileBuilder.isDue(current: profile, sources: Self.sources, now: now, force: true))
        let nothing = PersonProfileSources(name: nil, memories: [], recentAsks: [], integrations: ["Gmail"], mateJobs: [])
        #expect(!PersonProfileBuilder.isDue(current: .empty, sources: nothing, now: now, force: true))
    }

    @Test func removedLinesAreNeverAddedBack() {
        var profile = PersonProfile(goals: [.init(text: "Grow HeyMate", status: "active")])
        profile.removed = ["Learn Blender"]
        let prompt = PersonProfileBuilder.userPrompt(current: profile, sources: Self.sources)
        #expect(prompt.contains("Never add them back"))
        #expect(prompt.contains("- Learn Blender"))
        #expect(prompt.contains("Their name: Sam"))
    }

    @Test func savesAndLoadsRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("profile-\(UUID()).json")
        defer { PersonProfileStore.clear(at: url) }
        var profile = PersonProfile(goals: [.init(text: "Grow HeyMate", status: "active")])
        profile.updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        PersonProfileStore.save(profile, to: url)
        #expect(PersonProfileStore.load(from: url) == profile)
        PersonProfileStore.clear(at: url)
        #expect(PersonProfileStore.load(from: url) == .empty)
    }

    @Test func checkInsSeeTheProfile() {
        var inputs = MateHeartbeatContext.Inputs(mateName: "Ivy", job: "Research", soul: "", now: Date())
        inputs.profile = "## Goals\n- Grow HeyMate"
        #expect(MateHeartbeatContext.render(inputs).contains("what they are working toward (their profile"))
        #expect(MateHeartbeatPrompt.system(mateName: "Ivy", job: "Research", soul: "").contains("project, active goal, date and waiting person"))
    }

    @Test func typingSkipsTheVoicePermissionPages() {
        let all = PermissionWalkthroughPlan.steps(alreadyGranted: [], needsSpeechRecognition: true)
        #expect(all.contains(.microphone) && all.contains(.speech))
        let typed = PermissionWalkthroughPlan.steps(alreadyGranted: [], needsSpeechRecognition: true, includesVoice: false)
        #expect(!typed.contains(.microphone) && !typed.contains(.speech))
        #expect(typed.contains(.screenRecording))
    }
}

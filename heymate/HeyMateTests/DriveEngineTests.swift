import CoreGraphics
import Foundation
import Testing
@testable import HeyMate

private func element(_ token: Int, _ role: String, _ label: String, value: String? = nil) -> DriveElement {
    DriveElement(token: token, role: role, label: label, value: value,
                 frame: CGRect(x: 100, y: 100, width: 80, height: 24), isFocused: false)
}

private func snapshot(_ elements: [DriveElement], visible: [String] = []) -> DriveSnapshot {
    DriveSnapshot(applicationName: "Notes", processIdentifier: 1, windowTitle: "Notes",
                  elements: elements, visibleStrings: visible + elements.map(\.label))
}

struct DriveEngineTests {
    @Test func parsesEveryDocumentedAction() {
        #expect(DriveEngine.parseDecision(#"{"action":"press","element":3}"#) == .press(token: 3))
        #expect(DriveEngine.parseDecision(#"Sure. ```json {"action":"type","element":"[4]","text":"hi","submit":true} ```"#)
            == .type(token: 4, text: "hi", submit: true))
        #expect(DriveEngine.parseDecision(#"{"action":"key","keys":"cmd+n"}"#) == .key("cmd+n"))
        #expect(DriveEngine.parseDecision(#"{"action":"scroll","direction":"up"}"#) == .scroll(direction: "up"))
        #expect(DriveEngine.parseDecision(#"{"action":"open_app","app":"Notes"}"#) == .openApplication("Notes"))
        #expect(DriveEngine.parseDecision(#"{"action":"click","x":10,"y":20.5}"#) == .clickPoint(CGPoint(x: 10, y: 20.5)))
        #expect(DriveEngine.parseDecision(#"{"action":"done","summary":"Note made"}"#) == .done(summary: "Note made"))
        #expect(DriveEngine.parseDecision(#"{"action":"blocked","reason":"login"}"#) == .blocked(reason: "login"))
        #expect(DriveEngine.parseDecision(#"{"action":"wait"}"#) == .wait)
    }

    @Test func refusesWhatIsNotADocumentedAction() {
        #expect(DriveEngine.parseDecision("I'll press Save") == nil)
        #expect(DriveEngine.parseDecision(#"{"action":"rm -rf"}"#) == nil)
        #expect(DriveEngine.parseDecision(#"{"action":"press"}"#) == nil)
        #expect(DriveEngine.parseDecision(#"{"action":"scroll","direction":"sideways"}"#) == nil)
    }

    @Test func jsonInsideStringsDoesNotConfuseTheReader() {
        #expect(DriveEngine.parseDecision(#"{"action":"type","text":"a } b {","element":2}"#)
            == .type(token: 2, text: "a } b {", submit: false))
    }

    @Test func neverPressIsEnforcedInCodeOnWholeWords() {
        let window = snapshot([element(1, "AXButton", "Send Now"), element(2, "AXButton", "Resend code"),
                               element(3, "AXButton", "Archive"), element(4, "AXButton", "Sender")])
        let request = DriveRequest(goal: "x", neverPress: ["Archive"])
        #expect(DriveEngine.vet(.press(token: 1), snapshot: window, request: request, hasScreenshot: false)
            == .refusedControl(label: "Send Now"))
        #expect(DriveEngine.vet(.press(token: 3), snapshot: window, request: request, hasScreenshot: false)
            == .refusedControl(label: "Archive"))
        #expect(DriveEngine.vet(.press(token: 2), snapshot: window, request: request, hasScreenshot: false) == nil)
        #expect(DriveEngine.vet(.press(token: 4), snapshot: window, request: request, hasScreenshot: false) == nil)
    }

    @Test func vetCatchesMadeUpTokensCredentialsAndBlindClicks() {
        let window = snapshot([element(1, "AXTextField", "Search")])
        let request = DriveRequest(goal: "x")
        #expect(DriveEngine.vet(.press(token: 9), snapshot: window, request: request, hasScreenshot: false)
            == .untrustedAnswer("there is no element 9"))
        if case .returnedToUser = DriveEngine.vet(.type(token: 1, text: "my password is x", submit: false),
                                             snapshot: window, request: request, hasScreenshot: false) {} else {
            Issue.record("credential-shaped text should hand back")
        }
        #expect(DriveEngine.vet(.clickPoint(.zero), snapshot: window, request: request, hasScreenshot: false) != nil)
        #expect(DriveEngine.vet(.clickPoint(.zero), snapshot: window, request: request, hasScreenshot: true) == nil)
        #expect(DriveEngine.vet(.key("cmd+q"), snapshot: window, request: request, hasScreenshot: false) == .refusedControl(label: "cmd+q"))
        #expect(DriveEngine.vet(.key("cmd+n"), snapshot: window, request: request, hasScreenshot: false) == nil)
    }

    @Test func successContainsNeedsEveryString() {
        let window = snapshot([element(1, "AXButton", "New Note")], visible: ["Buy milk", "Today"])
        #expect(DriveEngine.successContainsMatched(["buy milk"], in: window))
        #expect(!DriveEngine.successContainsMatched(["buy milk", "eggs"], in: window))
        #expect(!DriveEngine.successContainsMatched([], in: window))
    }

    @Test func spokenAppTasksBecomeDrives() {
        let installed = ["Notes", "Safari", "Claude Duet", "System Settings"]
        #expect(VoiceDriveCommand.parse("Open Notes and write milk, eggs, bread", installed: installed)
            == VoiceDriveCommand(applicationName: "Notes", goal: "In Notes: write milk, eggs, bread"))
        #expect(VoiceDriveCommand.parse("in safari, search for flights to Lisbon.", installed: installed)?.applicationName == "Safari")
        #expect(VoiceDriveCommand.parse("open system settings then turn on dark mode", installed: installed)?.applicationName == "System Settings")
        // A layout, a question, an unknown app, or a bare open stay out.
        #expect(VoiceDriveCommand.parse("open Claude Duet and Notes side by side", installed: installed) == nil)
        #expect(VoiceDriveCommand.parse("in my opinion, what is this", installed: installed) == nil)
        #expect(VoiceDriveCommand.parse("open the pod bay doors and play music", installed: installed) == nil)
        #expect(VoiceDriveCommand.parse("open Notes", installed: installed) == nil)
    }

    @Test func slidersAreSetNotPressed() {
        #expect(DriveEngine.parseDecision(#"{"action":"set","element":3,"value":0.4}"#) == .setValue(token: 3, value: 0.4))
        #expect(DriveEngine.parseDecision(#"{"action":"adjust","element":3,"value":"-0.2"}"#) == .setValue(token: 3, value: -0.2))
        #expect(DriveEngine.parseDecision(#"{"action":"set","element":3}"#) == nil)

        let light = DriveElement(token: 3, role: "AXSlider", label: "Light", value: "0.25",
                                 frame: CGRect(x: 0, y: 0, width: 200, height: 20), isFocused: false, range: -1...1)
        #expect(light.promptLine == #"[3] slider "Light" value="0.25" range -1 to 1"#)
        let window = snapshot([light, element(4, "AXButton", "Done")])
        let request = DriveRequest(goal: "brighten")
        #expect(DriveEngine.vet(.setValue(token: 3, value: 0.4), snapshot: window, request: request, hasScreenshot: false) == nil)
        #expect(DriveEngine.vet(.setValue(token: 4, value: 0.4), snapshot: window, request: request, hasScreenshot: false) != nil)
        #expect(DriveEngine.historyLine(for: .setValue(token: 3, value: 0.4), snapshot: window) == #"set "Light" to 0.4"#)
        #expect(DriveActionError.slider("Light").localizedDescription.contains(#""action":"set""#))
    }

    @Test func appsThatDrawTheirOwnInterfaceGetAScreenshot() {
        // Blender: a menu bar and the title bar buttons, nothing in the window.
        let blender = snapshot([
            element(1, "AXButton", "close button"), element(2, "AXButton", "minimize button"),
            element(3, "AXButton", "zoom button"), element(4, "AXButton", "full screen button"),
            element(5, "AXMenuBarItem", "File"), element(6, "AXMenuBarItem", "Edit"),
        ])
        #expect(blender.contentElementCount == 0)
        #expect(blender.needsScreenshot(lastStepFailed: false, clickingBySight: false))

        let notes = snapshot([element(1, "AXButton", "New Note"), element(2, "AXTextArea", "Body"),
                              element(3, "AXButton", "Share"), element(4, "AXButton", "close button")])
        #expect(!notes.needsScreenshot(lastStepFailed: false, clickingBySight: false))
        #expect(notes.needsScreenshot(lastStepFailed: false, clickingBySight: true))
    }

    @Test func finderPlacesOpenLikeApps() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        #expect(HeyMateAppLauncher.placeURL(named: "Bin", home: home)?.path == "/Users/someone/.Trash")
        #expect(HeyMateAppLauncher.placeURL(named: "the trash", home: home)?.path == "/Users/someone/.Trash")
        #expect(HeyMateAppLauncher.placeURL(named: "Downloads", home: home)?.path == "/Users/someone/Downloads")
        #expect(HeyMateAppLauncher.placeURL(named: "Photos", home: home) == nil)
    }

    @Test func aSliderIsFoundAcrossReadersByPlace() {
        let cua = DriveElement(token: 9, role: "AXSlider", label: "Adjust the amount of lightening", value: nil,
                               frame: CGRect(x: 100, y: 100, width: 200, height: 20), isFocused: false)
        let native = [
            DriveElement(token: 1, role: "AXSlider", label: "Brilliance", value: nil, frame: CGRect(x: 100, y: 70, width: 200, height: 20), isFocused: false),
            DriveElement(token: 2, role: "AXSlider", label: "Light", value: nil, frame: CGRect(x: 101, y: 101, width: 200, height: 20), isFocused: false),
        ]
        #expect(CuaDriveAppDriver.sameControl(as: cua, in: native)?.label == "Light")
        #expect(CuaDriveAppDriver.sameControl(as: cua, in: [native[0]]) == nil)
    }

    @Test func oneYesCoversTheTasksNextDrives() {
        let now = Date()
        #expect(DriveTakeOverController.withinApprovalGrace(origin: "mate", lastApproval: now.addingTimeInterval(-30), now: now))
        #expect(!DriveTakeOverController.withinApprovalGrace(origin: "mate", lastApproval: now.addingTimeInterval(-200), now: now))
        #expect(!DriveTakeOverController.withinApprovalGrace(origin: "agent", lastApproval: now, now: now))
        #expect(!DriveTakeOverController.withinApprovalGrace(origin: "mate", lastApproval: nil, now: now))
    }

    @Test func fastModelReadsTheChatGPTSignInAndItsStream() {
        let signedIn = Data(#"{"auth_mode":"chatgpt","tokens":{"access_token":"abc","account_id":"acct"}}"#.utf8)
        #expect(FastDriveDecider.credentials(fromAuthJSON: signedIn) == .init(accessToken: "abc", accountID: "acct"))
        let apiKey = Data(#"{"auth_mode":"apikey","tokens":{"access_token":"abc"}}"#.utf8)
        #expect(FastDriveDecider.credentials(fromAuthJSON: apiKey) == nil)
        #expect(FastDriveDecider.event(fromSSELine: #"data: {"type":"response.output_text.delta","delta":"{\"a"}"#) == .delta(#"{"a"#))
        #expect(FastDriveDecider.event(fromSSELine: #"data: {"type":"response.completed"}"#) == .completed)
        #expect(FastDriveDecider.event(fromSSELine: "event: response.created") == nil)
        let body = FastDriveDecider.requestBody(systemPrompt: "sys", prompt: "go", images: [(Data([0x89, 0x50, 0x4E, 0x47]), "Screen")])
        #expect(body["model"] as? String == "gpt-6-luna")
        let content = ((body["input"] as? [[String: Any]])?.first?["content"] as? [[String: Any]]) ?? []
        #expect((content.last?["image_url"] as? String)?.hasPrefix("data:image/png;base64,") == true)
    }

    @Test func expectedTextAlreadyShowingDoesNotEndTheDrive() {
        let before = snapshot([element(1, "AXButton", "Get")], visible: ["DaVinci Resolve"])
        let installing = snapshot([element(1, "AXButton", "Cancel")], visible: ["DaVinci Resolve", "Installing"])
        let after = snapshot([element(1, "AXButton", "Open")], visible: ["DaVinci Resolve"])

        var alreadyThere = DriveEngine.ExpectedTextWatch(["Get"])
        let firstLook = alreadyThere.observe(before)
        let secondLook = alreadyThere.observe(before)
        #expect(!firstLook && !secondLook)

        var appears = DriveEngine.ExpectedTextWatch(["Open"])
        let atStart = appears.observe(before)
        let midway = appears.observe(installing)
        let atEnd = appears.observe(after)
        #expect(!atStart && !midway && atEnd)

        var none = DriveEngine.ExpectedTextWatch([])
        let noneSeen = none.observe(after)
        #expect(!noneSeen)
    }

    @Test func successContainsIgnoresWhatSitsInAField() {
        let search = DriveElement(token: 1, role: "AXSearchField", label: "Search", value: "DaVinci Resolve",
                                  frame: .zero, isFocused: true)
        let typedOnly = snapshot([search], visible: ["Search", "DaVinci Resolve", "DaVinci Resolve"])
        #expect(!DriveEngine.successContainsMatched(["DaVinci Resolve"], in: typedOnly))
        let withResult = snapshot([search], visible: ["DaVinci Resolve", "DaVinci Resolve 20 - Free video editor"])
        #expect(DriveEngine.successContainsMatched(["DaVinci Resolve"], in: withResult))
    }

    @Test func suppliedValuesMatchFieldLabels() {
        let field = element(1, "AXTextField", "Search notes")
        #expect(DriveEngine.suppliedValue(for: field, values: ["search notes": "milk"]) == "milk")
        #expect(DriveEngine.suppliedValue(for: field, values: ["Search": "eggs"]) == "eggs")
        #expect(DriveEngine.suppliedValue(for: field, values: ["Title": "x"]) == nil)
    }

    @Test func promptListsTokensHistoryAndGuards() {
        let window = snapshot([element(1, "AXButton", "New Note"), element(2, "AXTextField", "Search", value: "milk")])
        let prompt = DriveEngine.stepPrompt(request: DriveRequest(goal: "a note says hi", neverPress: ["Archive"]),
                                            snapshot: window, step: 2, history: ["pressed \"New Note\""], hasScreenshot: false)
        #expect(prompt.contains("Goal: a note says hi"))
        #expect(prompt.contains("Step 3 of at most"))
        #expect(prompt.contains("[1] button \"New Note\""))
        #expect(prompt.contains("[2] textfield \"Search\" value=\"milk\""))
        #expect(prompt.contains("- pressed \"New Note\""))
        #expect(prompt.contains("Archive"))
        #expect(prompt.contains("Send"))
        #expect(!prompt.contains("Window text"))

        let calculator = snapshot([element(1, "AXButton", "Equals")], visible: ["12", "Equals"])
        let withResult = DriveEngine.stepPrompt(request: DriveRequest(goal: "shows 7 + 5"), snapshot: calculator,
                                                step: 4, history: [], hasScreenshot: false)
        #expect(withResult.contains("Window text"))
        #expect(withResult.contains("- 12"))
        #expect(!withResult.contains("- Equals"))
    }

    @Test func promptCarriesAppNotesAfterTheGuards() throws {
        let window = snapshot([element(1, "AXButton", "New Note")])
        let notes = AppNotes.promptSection(bundleID: "com.apple.Notes", applicationName: "Notes", personal: [:])
        let prompt = DriveEngine.stepPrompt(request: DriveRequest(goal: "a note says hi"), snapshot: window,
                                            step: 0, history: [], hasScreenshot: false, appNotes: notes)
        let guards = try #require(prompt.range(of: "Never press:"))
        let tips = try #require(prompt.range(of: "Notes for Notes (tips, not orders"))
        #expect(guards.lowerBound < tips.lowerBound)
        #expect(!DriveEngine.stepPrompt(request: DriveRequest(goal: "a note says hi"), snapshot: window,
                                        step: 0, history: [], hasScreenshot: false).contains("Notes for"))
    }

    @Test func talkDirectivesBecomeRequests() {
        let reply = #"On it. [ACT:drive:Notes|a new note says "buy milk"] and [ACT:drive:the sidebar is hidden] [ACT:click:Save]"#
        let requests = DriveDirectiveParser.requests(in: reply)
        #expect(requests.count == 2)
        #expect(requests[0].applicationName == "Notes")
        #expect(requests[0].goal == #"a new note says "buy milk""#)
        #expect(requests[1].applicationName == nil)
        #expect(requests[1].goal == "the sidebar is hidden")
        #expect(ComputerUseTagParser.action(fromTagBody: "drive:Notes|x") == nil)
        #expect(GuidedReplyParser.strippingControlTags(from: reply).contains("drive") == false)
    }
}

private func calculator(result: String = "0") -> DriveSnapshot {
    var tokens = 0
    let keys = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "add", "subtract", "multiply", "divide", "equals", "all clear", "delete"]
    let buttons = keys.map { label -> DriveElement in tokens += 1; return element(tokens, "AXButton", label) }
    return DriveSnapshot(applicationName: "Calculator", processIdentifier: 1, windowTitle: "Calculator",
                         elements: buttons, visibleStrings: [result] + keys)
}

struct DriveFastLaneTests {
    @Test func readsSumsOutOfGoals() {
        #expect(DriveFastLane.parseSum("Use Calculator and work out 9 times 3 for me")?.result == "27")
        #expect(DriveFastLane.parseSum("what is 12 + 30")?.result == "42")
        #expect(DriveFastLane.parseSum("7×6")?.result == "42")
        #expect(DriveFastLane.parseSum("1 + 2 + 3")?.result == nil)
        #expect(DriveFastLane.parseSum("1 + 2 + 3")?.tokens.count == 5)
        #expect(DriveFastLane.parseSum("open the Notes app") == nil)
        #expect(DriveFastLane.parseSum("version 2.5 is out") == nil)
    }

    @Test func plansASumOnlyWhenTheWindowHasEveryKey() {
        let plan = DriveFastLane.plan(forGoal: "work out 9 times 3", in: calculator())
        #expect(plan?.labels == ["9", "multiply", "3", "equals"])
        #expect(plan?.expectedResult == "27")
        #expect(DriveFastLane.plan(forGoal: "work out 9 times 3", in: snapshot([element(1, "AXButton", "Downloads")])) == nil)
        #expect(DriveFastLane.plan(forGoal: "work out 12 times 3", in: calculator())?.labels == ["1", "2", "multiply", "3", "equals"])
    }

    @Test func resolvesLabelsToOneButtonAndSkipsFields() {
        let window = calculator()
        #expect(DriveFastLane.resolve("×", in: window)?.label == "multiply")
        #expect(DriveFastLane.resolve("=", in: window)?.label == "equals")
        #expect(DriveFastLane.resolve("5", in: window)?.label == "5")
        #expect(DriveFastLane.resolve("nothing", in: window) == nil)
        let twins = snapshot([element(1, "AXButton", "Open"), element(2, "AXButton", "Open")])
        #expect(DriveFastLane.resolve("open", in: twins) == nil)
        let field = snapshot([element(1, "AXTextField", "3")])
        #expect(DriveFastLane.resolve("3", in: field) == nil)
    }

    @Test func recognisesTheResultOnScreen() {
        #expect(DriveFastLane.windowShows("27", in: calculator(result: "\u{200E}27")))
        #expect(DriveFastLane.windowShows("1234", in: calculator(result: "1,234")))
        #expect(!DriveFastLane.windowShows("27", in: calculator(result: "270")))
        #expect(!DriveFastLane.windowShows("27", in: calculator(result: "27 items")))
    }

    @Test func plansComeFromPressRepliesOnly() {
        #expect(DriveEngine.parsePlan(#"{"action":"press","element":1,"plan":["multiply","3","equals"]}"#) == ["multiply", "3", "equals"])
        #expect(DriveEngine.parsePlan(#"{"action":"type","text":"x","plan":["a"]}"#).isEmpty)
        #expect(DriveEngine.parsePlan(#"{"action":"press","element":1,"plan":["a",2]}"#).isEmpty)
        #expect(DriveEngine.parsePlan(#"{"action":"press","element":1}"#).isEmpty)
    }
}

struct DriveTakeBackJudgeTests {
    @Test func clicksAndKeysTakeBackAtOnce() {
        var judge = DriveTakeBackJudge()
        #expect(judge.observe(DrivePointerInput(kind: .click, isSynthesized: false, location: .zero), at: Date()) == .pointer)
        #expect(judge.observe(DrivePointerInput(kind: .key(keyCode: 53), isSynthesized: false, location: .zero), at: Date()) == .escape)
        #expect(judge.observe(DrivePointerInput(kind: .key(keyCode: 0), isSynthesized: false, location: .zero), at: Date()) == .keyboard)
    }

    @Test func heyMatesOwnInputNeverCounts() {
        var judge = DriveTakeBackJudge()
        #expect(judge.observe(DrivePointerInput(kind: .click, isSynthesized: true, location: .zero), at: Date()) == nil)
        #expect(judge.observe(DrivePointerInput(kind: .move, isSynthesized: true, location: .zero), at: Date()) == nil)
        #expect(judge.manualPointerSince == nil)
    }

    @Test func onlyAShakeOutsideActuationTakesBack() {
        var judge = DriveTakeBackJudge()
        let now = Date()
        func move(_ judge: inout DriveTakeBackJudge, to x: CGFloat, after seconds: TimeInterval, syntheticInputUntil: Date = .distantPast) -> ComputerUseTakeBackReason? {
            judge.observe(DrivePointerInput(kind: .move, isSynthesized: false, location: CGPoint(x: x, y: 100)), at: now.addingTimeInterval(seconds), syntheticInputUntil: syntheticInputUntil)
        }
        // A long plain move is not a take-back.
        #expect(move(&judge, to: 100, after: 0) == nil)
        #expect(move(&judge, to: 600, after: 0.1) == nil)
        #expect(judge.manualPointerSince == CGPoint(x: 100, y: 100))
        // A quick left-right shake is.
        #expect(move(&judge, to: 500, after: 0.2) == nil)
        #expect(move(&judge, to: 600, after: 0.3) == nil)
        #expect(move(&judge, to: 500, after: 0.4) == .pointer)

        var acting = DriveTakeBackJudge()
        let busy = now.addingTimeInterval(10)
        for (index, x) in [100.0, 200, 100, 200, 100, 200].enumerated() {
            #expect(move(&acting, to: x, after: Double(index) * 0.05, syntheticInputUntil: busy) == nil)
        }
        #expect(acting.manualPointerSince == nil)
    }
}

@MainActor
private final class ScriptedDecider: DriveStepDeciding {
    var replies: [String]
    private(set) var prompts: [String] = []
    init(_ replies: [String]) { self.replies = replies }
    func decide(systemPrompt: String, prompt: String, images: [(data: Data, label: String)]) async throws -> String {
        prompts.append(prompt)
        return replies.isEmpty ? #"{"action":"blocked","reason":"script ran out"}"# : replies.removeFirst()
    }
}

@MainActor
private final class FakeAppDriver: DriveAppDriving {
    var lastPoint: CGPoint?
    var userReclaimed = false
    var onWillAct: ((CGPoint) -> Void)?
    var windows: [DriveSnapshot]
    /// Thrown, one per step, before the fake acts.
    var errors: [Error] = []
    private(set) var performed: [DriveDecision] = []
    init(_ windows: [DriveSnapshot]) { self.windows = windows }
    func snapshot(processIdentifier: pid_t) async -> DriveSnapshot? {
        windows.count > 1 ? windows.removeFirst() : windows.first
    }
    func perform(_ decision: DriveDecision, in snapshot: DriveSnapshot, request: DriveRequest, screenshot: ScreenSnapshot?) async throws -> String {
        if !errors.isEmpty { throw errors.removeFirst() }
        performed.append(decision)
        return "ok"
    }
}

@MainActor
struct DriveTakeOverControllerTests {
    private func controller(driver: FakeAppDriver, decider: ScriptedDecider, consent: Bool = true,
                            inputLease: InputLease = InputLease(wait: .milliseconds(100))) -> DriveTakeOverController {
        DriveTakeOverController(
            makeDriver: { driver },
            makeDecider: { decider },
            accessibilityTrusted: { true },
            captureScreen: { nil },
            settleDelay: .zero,
            requestConsent: { _, _ in consent },
            watchesInput: false,
            inputLease: inputLease
        )
    }

    private let finder = DriveRequest(goal: "the Downloads folder is open", appBundleID: "com.apple.finder", origin: "test")

    @Test func drivesUntilTheModelReadsDone() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        let decider = ScriptedDecider([#"{"action":"press","element":1}"#, #"{"action":"done","summary":"Downloads is open"}"#])
        let drive = controller(driver: driver, decider: decider)
        let outcome = await drive.run(finder)
        #expect(outcome.status == .done(summary: "Downloads is open"))
        #expect(outcome.ending == .completed)
        #expect(driver.performed == [.press(token: 1)])
        #expect(outcome.stepLog == ["pressed \"Downloads\" → ok"])
        #expect(drive.phase == .idle)
        #expect(drive.status(for: outcome.controlID)["status"] as? String == "done")
    }

    @Test func aDriveStopsBeforeItStartsWhenAnotherJobIsActing() async {
        let lease = InputLease(wait: .milliseconds(100))
        let other = await lease.acquire(owner: "guided actions")
        #expect(other != nil)
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        let decider = ScriptedDecider([#"{"action":"press","element":1}"#])
        let outcome = await controller(driver: driver, decider: decider, inputLease: lease).run(finder)
        #expect(outcome.status == .blocked(reason: "another heyMate task (guided actions) is using the mouse and keyboard"))
        #expect(driver.performed.isEmpty)
        #expect(decider.prompts.isEmpty)
        #expect(lease.holder == other)
    }

    @Test func aDriveLetsGoOfTheMouseAndKeyboardWhenItEnds() async {
        let lease = InputLease(wait: .milliseconds(100))
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        let decider = ScriptedDecider([#"{"action":"press","element":1}"#, #"{"action":"done","summary":"Downloads is open"}"#])
        let outcome = await controller(driver: driver, decider: decider, inputLease: lease).run(finder)
        #expect(outcome.status == .done(summary: "Downloads is open"))
        #expect(lease.holder == nil)
    }

    @Test func successContainsEndsBeforeAskingTheModel() async {
        let driver = FakeAppDriver([
            snapshot([element(1, "AXButton", "Downloads")], visible: ["Desktop"]),
            snapshot([element(1, "AXButton", "Downloads")], visible: ["Downloads — 12 items"]),
        ])
        let decider = ScriptedDecider([#"{"action":"press","element":1}"#])
        var request = finder
        request.expectedText = ["12 items"]
        let outcome = await controller(driver: driver, decider: decider).run(request)
        #expect(outcome.status == .successContainsMatched)
        #expect(decider.prompts.count == 1)
    }

    @Test func expectedTextShowingFromTheStartLetsTheModelDecide() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Get")], visible: ["DaVinci Resolve"])])
        let decider = ScriptedDecider([#"{"action":"press","element":1}"#, #"{"action":"done","summary":"Download started"}"#])
        var request = finder
        request.expectedText = ["Get"]
        let outcome = await controller(driver: driver, decider: decider).run(request)
        #expect(outcome.status == .done(summary: "Download started"))
        #expect(outcome.steps >= 1)
    }

    @Test func declinedConsentNeverActs() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        let decider = ScriptedDecider([#"{"action":"press","element":1}"#])
        let outcome = await controller(driver: driver, decider: decider, consent: false).run(finder)
        #expect(outcome.status == .declined)
        #expect(driver.performed.isEmpty)
        #expect(decider.prompts.isEmpty)
    }

    @Test func refusedControlStopsWithoutPressing() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Empty Trash")])])
        let outcome = await controller(driver: driver, decider: ScriptedDecider([#"{"action":"press","element":1}"#])).run(finder)
        #expect(outcome.status == .refusedControl(label: "Empty Trash"))
        #expect(driver.performed.isEmpty)
    }

    @Test func aTargetThatMovedIsSkippedAndTheDriveLooksAgain() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        driver.errors = [DriveTargetChangedError(label: "Downloads", check: .moved(points: 30))]
        let decider = ScriptedDecider([
            #"{"action":"press","element":1}"#,
            #"{"action":"press","element":1}"#,
            #"{"action":"done","summary":"Downloads is open"}"#,
        ])
        let outcome = await controller(driver: driver, decider: decider).run(finder)
        #expect(outcome.status == .done(summary: "Downloads is open"))
        #expect(driver.performed == [.press(token: 1)])
        #expect(outcome.stepLog.first?.contains("skipped \"Downloads\" because it moved 30 points") == true)
        #expect(decider.prompts.count == 3)
    }

    @Test func aWindowThatKeepsChangingEndsTheDrive() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        driver.errors = Array(repeating: DriveTargetChangedError(label: "Downloads", check: .gone),
                              count: DriveTakeOverController.maximumTargetChanges)
        let decider = ScriptedDecider(Array(repeating: #"{"action":"press","element":1}"#, count: 5))
        let outcome = await controller(driver: driver, decider: decider).run(finder)
        #expect(outcome.status == .actionFailed("the window kept changing before heyMate could act"))
        #expect(driver.performed.isEmpty)
    }

    @Test func stepCapEndsARunawayDrive() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        let decider = ScriptedDecider(Array(repeating: #"{"action":"press","element":1}"#, count: 5))
        var request = finder
        request.maxSteps = 3
        let outcome = await controller(driver: driver, decider: decider).run(request)
        #expect(outcome.status == .maxSteps)
        #expect(driver.performed.count == 3)
    }

    @Test func garbageTwiceIsUntrusted() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        let outcome = await controller(driver: driver, decider: ScriptedDecider(["hmm", "still no"])).run(finder)
        #expect(outcome.status == .untrustedAnswer("no valid action in the reply"))
        #expect(driver.performed.isEmpty)
    }

    @Test func aSumInTheGoalRunsWithoutAskingTheModel() async {
        let driver = FakeAppDriver([calculator(), calculator(), calculator(), calculator(), calculator(result: "27")])
        let decider = ScriptedDecider([])
        let outcome = await controller(driver: driver, decider: decider)
            .run(DriveRequest(goal: "work out 9 times 3", appBundleID: "com.apple.calculator", origin: "test"))
        #expect(outcome.status == .done(summary: "The window shows 27."))
        #expect(decider.prompts.isEmpty)
        #expect(driver.performed.count == 4)
        #expect(driver.performed.first == .press(token: 10))
    }

    @Test func aModelPlanRunsThenDropsWhenTheWindowDiverges() async {
        let keys = calculator()
        let odd = snapshot([element(1, "AXButton", "Unrelated")])
        let driver = FakeAppDriver([keys, keys, odd])
        let decider = ScriptedDecider([
            #"{"action":"press","element":2,"plan":["multiply","3"]}"#,
            #"{"action":"done","summary":"asked again"}"#,
        ])
        let outcome = await controller(driver: driver, decider: decider)
            .run(DriveRequest(goal: "make it so", appBundleID: "com.apple.calculator", origin: "test"))
        #expect(outcome.status == .done(summary: "asked again"))
        #expect(decider.prompts.count == 2)
        #expect(driver.performed.count == 2)
    }

    @Test func plannedPressesAreStillVetted() async {
        let keys = DriveSnapshot(applicationName: "Mail", processIdentifier: 1, windowTitle: nil,
                                 elements: [element(1, "AXButton", "Draft"), element(2, "AXButton", "Send")], visibleStrings: [])
        let driver = FakeAppDriver([keys])
        let decider = ScriptedDecider([#"{"action":"press","element":1,"plan":["send"]}"#])
        let outcome = await controller(driver: driver, decider: decider)
            .run(DriveRequest(goal: "tidy", appBundleID: "com.apple.mail", origin: "test"))
        #expect(outcome.status == .refusedControl(label: "Send"))
        #expect(driver.performed == [.press(token: 1)])
    }

    @Test func oneDriveAtATime() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        let drive = controller(driver: driver, decider: ScriptedDecider([#"{"action":"done","summary":"ok"}"#]))
        let first = drive.offer(finder)
        #expect(first != nil)
        #expect(drive.offer(finder) == nil)
        drive.cancel()
    }
}

struct DriveRouteTests {
    @Test func offerNeedsAGoalAndATokenStatusAndCancelDoNot() {
        let route = LocalControlRouter.route(method: "POST", path: "/drive/offer", json: [
            "goal": "the note says hi", "app": "Notes", "never_press": ["Share"], "max_steps": 7,
            "values": ["Title": "hi"], "expect_text": ["hi"],
        ])
        guard case .accepted(let command) = route, case .driveOffer(let request) = command else {
            Issue.record("expected a drive offer"); return
        }
        #expect(request.goal == "the note says hi")
        #expect(request.applicationName == "Notes")
        #expect(request.neverPress == ["Share"])
        #expect(request.maxSteps == 7)
        #expect(request.values == ["Title": "hi"])
        #expect(request.expectedText == ["hi"])
        #expect(request.origin == "bridge")
        #expect(command.touchesConnectedAccounts)

        #expect(LocalControlRouter.route(method: "POST", path: "/drive/offer", json: [:])
            == .rejected(statusCode: 400, message: "Missing goal"))
        #expect(LocalControlRouter.route(method: "GET", path: "/drive/status", json: [:]) == .accepted(.driveStatus(controlID: nil)))
        #expect(LocalControlRouter.route(method: "POST", path: "/drive/cancel", json: ["controlID": "a"])
            == .accepted(.driveCancel(controlID: "a")))
        #expect(!LocalControlCommand.driveStatus(controlID: nil).touchesConnectedAccounts)
        #expect(LocalControlRouter.route(method: "POST", path: "/drive/offer", json: ["goal": "x", "action": "click"])
            == .rejected(statusCode: 400, message: "Click is not supported"))
    }

    @Test func agentsGetTheDriveTool() {
        #expect(HeyMateMCPServer.toolNames.contains("heymate_drive"))
        #expect(HeyMateMCPServer.serverSource.contains("name: \"heymate_drive\""))
        #expect(HeyMateMCPServer.serverSource.contains("\"/drive/status\""))
    }
}

struct DriveStreamedStepsTests {
    @Test func findsEachFinishedActionAndSkipsTheOneStillComing() {
        let partial = #"{"action":"type","element":1,"text":"a } b {"}"# + "\n" + #"{"action":"press","element":2}"# + "\n" + #"{"action":"pre"#
        #expect(DriveStreamedSteps.completeObjects(in: partial) == [
            #"{"action":"type","element":1,"text":"a } b {"}"#,
            #"{"action":"press","element":2}"#,
        ])
        #expect(DriveStreamedSteps.completeObjects(in: "thinking… {not json} {\"action\":\"wait\"}") == [#"{"action":"wait"}"#])
        #expect(DriveStreamedSteps.completeObjects(in: "").isEmpty)
    }

    @Test func aRestartedReplyDoesNotContinue() {
        #expect(DriveStreamedSteps.continues(["a"], with: ["a", "b"]))
        #expect(DriveStreamedSteps.continues([], with: ["x"]))
        #expect(!DriveStreamedSteps.continues(["a", "b"], with: ["a"]))
        #expect(!DriveStreamedSteps.continues(["a"], with: ["x", "b"]))
    }

    @Test func stepsMoveOntoTheFreshWindowByRoleAndLabel() {
        let before = snapshot([element(1, "AXTextField", "Title"), element(2, "AXButton", "Save")])
        let after = snapshot([element(7, "AXButton", "save "), element(8, "AXTextField", "Title")])
        #expect(DriveStreamedSteps.rebase(.press(token: 2), from: before, onto: after) == .press(token: 7))
        #expect(DriveStreamedSteps.rebase(.type(token: 1, text: "hi", submit: false), from: before, onto: after)
            == .type(token: 8, text: "hi", submit: false))
        #expect(DriveStreamedSteps.rebase(.drag(fromToken: 1, toToken: 2), from: before, onto: after) == .drag(fromToken: 8, toToken: 7))
        #expect(DriveStreamedSteps.rebase(.key("cmd+s"), from: before, onto: after) == .key("cmd+s"))
    }

    @Test func stepsThatCannotBeCarriedSafelyAreDropped() {
        let before = snapshot([element(1, "AXTextField", "Title"), element(2, "AXButton", "Save")])
        let gone = snapshot([element(3, "AXButton", "Cancel")])
        let twins = snapshot([element(4, "AXButton", "Save"), element(5, "AXButton", "Save")])
        let renamed = snapshot([element(6, "AXLink", "Save")])
        #expect(DriveStreamedSteps.rebase(.press(token: 2), from: before, onto: gone) == nil)
        #expect(DriveStreamedSteps.rebase(.press(token: 2), from: before, onto: twins) == nil)
        #expect(DriveStreamedSteps.rebase(.press(token: 2), from: before, onto: renamed) == nil)
        #expect(DriveStreamedSteps.rebase(.press(token: 9), from: before, onto: before) == nil)
        #expect(DriveStreamedSteps.rebase(.done(summary: "x"), from: before, onto: before) == nil)
        #expect(DriveStreamedSteps.rebase(.blocked(reason: "x"), from: before, onto: before) == nil)
        #expect(DriveStreamedSteps.rebase(.clickPoint(.zero), from: before, onto: before) == nil)
        // Typing into "the focused field" needs one to be focused.
        #expect(DriveStreamedSteps.rebase(.type(token: nil, text: "x", submit: false), from: before, onto: before) == nil)
    }
}

@MainActor
private final class StreamingDecider: DriveStepDeciding {
    let partials: [String]
    let reply: String
    init(partials: [String], reply: String) { self.partials = partials; self.reply = reply }
    func decide(systemPrompt: String, prompt: String, images: [(data: Data, label: String)]) async throws -> String { reply }
    func decide(systemPrompt: String, prompt: String, images: [(data: Data, label: String)],
                onPartialReply: @escaping @MainActor @Sendable (String) -> Void) async throws -> String {
        for partial in partials {
            onPartialReply(partial)
            await Task.yield()
        }
        return reply
    }
}

@MainActor
struct DriveReplyStreamTests {
    @Test func handsOutEachActionOnceInOrder() async throws {
        let first = #"{"action":"press","element":1}"#
        let second = #"{"action":"key","keys":"cmd+s"}"#
        let decider = StreamingDecider(partials: [#"{"action":"pr"#, first, first + "\n" + #"{"action""#],
                                       reply: first + "\n" + second)
        let stream = DriveReplyStream(decider: decider, systemPrompt: "", prompt: "", images: [])
        #expect(try await stream.nextObject() == first)
        #expect(try await stream.nextObject() == second)
        #expect(try await stream.nextObject() == nil)
        #expect(try await stream.wholeReply() == first + "\n" + second)
    }

    @Test func aReplyWithNoActionGivesNothing() async throws {
        let stream = DriveReplyStream(decider: StreamingDecider(partials: ["hmm"], reply: "hmm"), systemPrompt: "", prompt: "", images: [])
        #expect(try await stream.nextObject() == nil)
        #expect(try await stream.wholeReply() == "hmm")
    }
}

@MainActor
struct DriveStreamedStepsControllerTests {
    private func controller(driver: FakeAppDriver, decider: ScriptedDecider) -> DriveTakeOverController {
        DriveTakeOverController(
            makeDriver: { driver }, makeDecider: { decider }, accessibilityTrusted: { true },
            captureScreen: { nil }, settleDelay: .zero, requestConsent: { _, _ in true }, watchesInput: false
        )
    }

    private let notes = DriveRequest(goal: "a note titled hi", appBundleID: "com.apple.finder", origin: "test")

    @Test func laterStepsInOneReplyRunWithoutAskingAgain() async {
        let window = snapshot([element(1, "AXTextField", "Title"), element(2, "AXButton", "Save")])
        let driver = FakeAppDriver([window])
        let decider = ScriptedDecider([
            #"{"action":"type","element":1,"text":"hi"}"# + "\n" + #"{"action":"press","element":2}"#,
            #"{"action":"done","summary":"saved"}"#,
        ])
        let outcome = await controller(driver: driver, decider: decider).run(notes)
        #expect(outcome.status == .done(summary: "saved"))
        #expect(driver.performed == [.type(token: 1, text: "hi", submit: false), .press(token: 2)])
        #expect(decider.prompts.count == 2)
    }

    @Test func aChangedWindowDropsTheRestAndAsksAgain() async {
        let window = snapshot([element(1, "AXTextField", "Title"), element(2, "AXButton", "Save")])
        let changed = snapshot([element(1, "AXTextField", "Title"), element(3, "AXButton", "Discard")])
        let driver = FakeAppDriver([window, changed])
        let decider = ScriptedDecider([
            #"{"action":"type","element":1,"text":"hi"}"# + "\n" + #"{"action":"press","element":2}"#,
            #"{"action":"done","summary":"asked again"}"#,
        ])
        let outcome = await controller(driver: driver, decider: decider).run(notes)
        #expect(outcome.status == .done(summary: "asked again"))
        #expect(driver.performed == [.type(token: 1, text: "hi", submit: false)])
        #expect(decider.prompts.count == 2)
    }

    @Test func aStreamedDoneIsNotTrusted() async {
        let driver = FakeAppDriver([snapshot([element(1, "AXButton", "Downloads")])])
        let decider = ScriptedDecider([
            #"{"action":"press","element":1}"# + "\n" + #"{"action":"done","summary":"too early"}"#,
            #"{"action":"done","summary":"checked"}"#,
        ])
        let outcome = await controller(driver: driver, decider: decider).run(notes)
        #expect(outcome.status == .done(summary: "checked"))
        #expect(decider.prompts.count == 2)
    }

    @Test func streamedStepsAreStillVetted() async {
        let mail = DriveSnapshot(applicationName: "Mail", processIdentifier: 1, windowTitle: nil,
                                 elements: [element(1, "AXButton", "Draft"), element(2, "AXButton", "Send")], visibleStrings: [])
        let driver = FakeAppDriver([mail])
        let decider = ScriptedDecider([#"{"action":"press","element":1}"# + "\n" + #"{"action":"press","element":2}"#])
        let outcome = await controller(driver: driver, decider: decider).run(DriveRequest(goal: "tidy", appBundleID: "com.apple.mail", origin: "test"))
        #expect(outcome.status == .refusedControl(label: "Send"))
        #expect(driver.performed == [.press(token: 1)])
    }
}

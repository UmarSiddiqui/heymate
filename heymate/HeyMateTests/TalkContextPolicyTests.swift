import Testing
@testable import HeyMate

struct TalkContextPolicyTests {
    @Test func onlyDocumentQuestionsRequestTheActiveDocument() {
        for phrase in ["Summarize this PDF", "What does this web page say?", "Find the deadline in the entire document", "Summarize this"] {
            #expect(TalkContextPolicy.asksAboutActiveDocument(phrase), "\(phrase)")
        }
        for phrase in ["What time is it?", "Open this file", "Scroll this page", "What's on my screen?", "Explain PDF compression"] {
            #expect(!TalkContextPolicy.asksAboutActiveDocument(phrase), "\(phrase)")
        }
    }

    @Test func pushToTalkDoesNotGuessScreenIntentFromWording() {
        for phrase in ["yes", "again", "do you see it now", "and this one", "tell me a joke"] {
            #expect(TalkContextPolicy.shouldCaptureScreen(for: phrase, hasSpatialSelection: false, isPushToTalk: true))
        }
    }
    @Test func ordinaryTalkStaysTextOnly() {
        #expect(!TalkContextPolicy.shouldCaptureScreen(
            for: "explain database connection pooling",
            hasSpatialSelection: false
        ))
        #expect(!TalkContextPolicy.shouldCaptureScreen(
            for: "tell me a short joke",
            hasSpatialSelection: false
        ))
    }

    @Test func visibleAndSpatialRequestsKeepScreenContext() {
        #expect(TalkContextPolicy.shouldCaptureScreen(
            for: "what does this error mean",
            hasSpatialSelection: false
        ))
        #expect(TalkContextPolicy.shouldCaptureScreen(
            for: "click save",
            hasSpatialSelection: false
        ))
        #expect(TalkContextPolicy.shouldCaptureScreen(
            for: "explain it",
            hasSpatialSelection: true
        ))
    }

    @Test func guidanceRequestsKeepScreenContext() {
        for phrase in ["how do i export a video", "show me how to add a filter", "walk me through signing a pdf", "where is the share button"] {
            #expect(TalkContextPolicy.shouldCaptureScreen(for: phrase, hasSpatialSelection: false), "\(phrase)")
        }
    }

    @Test func perceptionQuestionsWithoutDemonstrativesKeepScreenContext() {
        for phrase in ["what am i looking at", "what do you see", "what's on my screen"] {
            #expect(TalkContextPolicy.shouldCaptureScreen(for: phrase, hasSpatialSelection: false), "\(phrase)")
        }
    }

    @Test func browserAndOnScreenActionsKeepScreenContext() {
        for phrase in [
            "use the browser to find flights to lisbon",
            "can you open chrome and check my inbox",
            "go to my github notifications",
            "search for the release notes",
            "close the other tabs",
            "hey mate, please open the website",
        ] {
            #expect(TalkContextPolicy.shouldCaptureScreen(for: phrase, hasSpatialSelection: false), "\(phrase)")
            #expect(TalkContextPolicy.asksToActOnScreen(phrase), "\(phrase)")
        }
        #expect(!TalkContextPolicy.asksToActOnScreen("tell me a short joke"))
        #expect(!TalkContextPolicy.asksToActOnScreen("explain database connection pooling"))
    }

    @Test func typedOnScreenActionInsideHeyMateStillCaptures() {
        #expect(TalkContextPolicy.allowCapture(
            wantsScreen: true,
            typedInsideHeyMate: true,
            frontmostIsHeyMate: true,
            actsOnScreen: true
        ))
    }

    @Test func typedChatInsideHeyMateDoesNotCaptureHeyMate() {
        #expect(!TalkContextPolicy.allowCapture(
            wantsScreen: true,
            typedInsideHeyMate: true,
            frontmostIsHeyMate: true
        ))
        #expect(TalkContextPolicy.allowCapture(
            wantsScreen: true,
            typedInsideHeyMate: false,
            frontmostIsHeyMate: true
        ))
        #expect(TalkContextPolicy.allowCapture(
            wantsScreen: true,
            typedInsideHeyMate: true,
            frontmostIsHeyMate: false
        ))
        #expect(!TalkContextPolicy.allowCapture(
            wantsScreen: false,
            typedInsideHeyMate: false,
            frontmostIsHeyMate: false
        ))
        #expect(TalkContextPolicy.allowCapture(
            wantsScreen: false,
            typedInsideHeyMate: true,
            frontmostIsHeyMate: true,
            hasSpatialSelection: true
        ))
    }

    @Test func replayDropsEarlierScreenshotPaths() {
        let kept = TalkContextPolicy.withoutPriorScreenshots(
            """
            look at this
            screenshot /var/folders/x/heymate-talk-1.jpg
            the button says Save
            """
        )
        #expect(kept.contains("look at this"))
        #expect(kept.contains("the button says Save"))
        #expect(!kept.contains("heymate-talk-1.jpg"))
        #expect(!kept.lowercased().contains("screenshot "))
    }
}

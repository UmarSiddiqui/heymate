import CoreGraphics
import Foundation
import Testing
@testable import HeyMate

struct InstantCommandTests {
    @Test func everydayPhrasesBecomeInstantCommands() {
        #expect(LocalVoiceAction.parse("Scroll down.", recentInstant: nil) == .instant(.scrollDown))
        #expect(LocalVoiceAction.parse("scroll up a bit", recentInstant: nil) == .instant(.scrollUp))
        #expect(LocalVoiceAction.parse("page down", recentInstant: nil) == .instant(.pageDown))
        #expect(LocalVoiceAction.parse("go to the top", recentInstant: nil) == .instant(.top))
        #expect(LocalVoiceAction.parse("Next tab please", recentInstant: nil) == .instant(.nextTab))
        #expect(LocalVoiceAction.parse("previous tab", recentInstant: nil) == .instant(.previousTab))
        #expect(LocalVoiceAction.parse("open a new tab", recentInstant: nil) == .instant(.newTab))
        #expect(LocalVoiceAction.parse("zoom in", recentInstant: nil) == .instant(.zoomIn))
        #expect(LocalVoiceAction.parse("zoom out", recentInstant: nil) == .instant(.zoomOut))
        #expect(LocalVoiceAction.parse("go back", recentInstant: nil) == .instant(.back))
        #expect(LocalVoiceAction.parse("refresh the page", recentInstant: nil) == .instant(.reload))
        #expect(LocalVoiceAction.parse("find on this page", recentInstant: nil) == .instant(.find))
    }

    @Test func questionsAndRequestsThatMentionTheWordsStayWithTalk() {
        #expect(LocalVoiceAction.parse("why did the page go back to the start", recentInstant: nil) == nil)
        #expect(LocalVoiceAction.parse("find my invoice from last week", recentInstant: nil) == nil)
        #expect(LocalVoiceAction.parse("forward", recentInstant: nil) == nil)
        #expect(LocalVoiceAction.parse("undo", recentInstant: nil) == nil)
        #expect(LocalVoiceAction.parse("close this tab", recentInstant: nil) == nil)
        #expect(LocalVoiceAction.parse("scroll down and summarise the article", recentInstant: nil) == nil)
    }

    @Test func againRepeatsOnlyARecentInstantCommand() {
        #expect(LocalVoiceAction.parse("again", recentInstant: .scrollDown) == .instant(.scrollDown))
        #expect(LocalVoiceAction.parse("a little more", recentInstant: .zoomIn) == .instant(.zoomIn))
        #expect(LocalVoiceAction.parse("again", recentInstant: nil) == nil)
        #expect(LocalVoiceAction.parse("more", recentInstant: nil) == nil)
    }

    @Test func existingShortcutsStillWin() {
        #expect(LocalVoiceAction.parse("volume up", recentInstant: .scrollDown) == .volumeUp)
        #expect(LocalVoiceAction.parse("open Safari", recentInstant: nil) == .openApp(name: "safari"))
        #expect(VoiceRouter.decide("next tab") == .local(.instant(.nextTab)))
    }

    @Test func memoryForgetsAfterTheRepeatWindow() {
        let memory = InstantCommandMemory()
        let start = Date()
        #expect(memory.recent(now: start) == nil)
        memory.record(.pageDown, at: start)
        #expect(memory.recent(now: start.addingTimeInterval(5)) == .pageDown)
        #expect(memory.recent(now: start.addingTimeInterval(InstantCommand.repeatWindow + 1)) == nil)
    }

    @Test func eachCommandMapsToTheUsualMacShortcut() {
        #expect(InstantCommand.newTab.input == .keys(keyCode: 17, flags: .maskCommand))
        #expect(InstantCommand.back.input == .keys(keyCode: 33, flags: .maskCommand))
        #expect(InstantCommand.previousTab.input == .keys(keyCode: 48, flags: [.maskControl, .maskShift]))
        #expect(InstantCommand.scrollDown.input == .scroll(lines: -InstantCommand.scrollLines))
        // Nothing here closes or quits.
        for command in InstantCommand.allCases {
            if case .keys(let code, let flags) = command.input {
                #expect(!(flags.contains(.maskCommand) && (code == 13 || code == 12)), "\(command) must not be ⌘W or ⌘Q")
            }
        }
    }
}

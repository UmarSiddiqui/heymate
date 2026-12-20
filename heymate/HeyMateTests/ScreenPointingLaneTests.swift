//
//  ScreenPointingLaneTests.swift
//  HeyMateTests
//

import CoreGraphics
import Foundation
import Testing
@testable import HeyMate

struct ScreenPointingLaneTests {
    private func control(_ label: String, _ frame: CGRect, role: String = "AXButton") -> AccessibleElement {
        AccessibleElement(role: role, label: label, title: label, description: nil, frame: frame, isEnabled: true,
                          applicationName: "Zoom")
    }

    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func whereQuestionsNameTheirTarget() {
        #expect(ScreenPointingLane.request(in: "Where's the mute button?") == .init(target: "mute"))
        #expect(ScreenPointingLane.request(in: "hey can you point to the export button on my screen")?.target == "export")
        #expect(ScreenPointingLane.request(in: "where is the share icon") == .init(target: "share"))
        #expect(ScreenPointingLane.request(in: "show me where the settings are")?.target == "settings")
        #expect(ScreenPointingLane.request(in: "Highlight the search bar")?.target == "search bar")
    }

    @Test func questionsWithoutOneThingStillPoint() {
        #expect(ScreenPointingLane.request(in: "point out three things on my screen") == .init(target: nil))
        #expect(ScreenPointingLane.request(in: "where do I click to export?") == .init(target: nil))
        #expect(ScreenPointingLane.request(in: "which button saves this") == .init(target: nil))
    }

    @Test func otherWorkStaysOnTheMatesModel() {
        #expect(ScreenPointingLane.request(in: "Draw a 3D steam train.") == nil)
        #expect(ScreenPointingLane.request(in: "how do I export this video") == nil)
        #expect(ScreenPointingLane.request(in: "show me how a jet engine works") == nil)
        #expect(ScreenPointingLane.request(in: "where are we on the launch plan") == nil)
        #expect(ScreenPointingLane.request(in: "point to the wheel and explain what it does") == nil)
        #expect(ScreenPointingLane.request(in: "what's on my calendar tomorrow") == nil)
    }

    @Test func oneClearControlIsPointedAtWithoutTheModel() {
        let mute = control("Mute", CGRect(x: 100, y: 40, width: 40, height: 30))
        let found = ScreenPointingLane.instantMatch(
            target: "mute", in: [control("Share Screen", CGRect(x: 200, y: 40, width: 40, height: 30)), mute], within: [screen])
        #expect(found == mute)
    }

    @Test func twoPlacesOrNoGoodMatchGoToTheModel() {
        let two = [control("Mute", CGRect(x: 100, y: 40, width: 40, height: 30)),
                   control("Mute", CGRect(x: 900, y: 600, width: 40, height: 30))]
        #expect(ScreenPointingLane.instantMatch(target: "mute", in: two, within: [screen]) == nil)
        // Contains is not enough, and a long label that only starts with the words is something else.
        let loose = [control("Unmute all", CGRect(x: 100, y: 40, width: 40, height: 30)),
                     control("Mute notifications for this conversation forever", CGRect(x: 300, y: 40, width: 40, height: 30))]
        #expect(ScreenPointingLane.instantMatch(target: "mute", in: loose, within: [screen]) == nil)
    }

    @Test func hiddenMenuItemsAndOffscreenControlsAreSkipped() {
        let menuItem = control("Export", CGRect(x: 100, y: 40, width: 80, height: 20), role: "AXMenuItem")
        let offscreen = control("Export", CGRect(x: 3000, y: 40, width: 80, height: 20))
        #expect(ScreenPointingLane.instantMatch(target: "export", in: [menuItem, offscreen], within: [screen]) == nil)
    }

    @Test func theReplyPointsInScreenshotPixels() {
        // A Retina screen: 1440x900 points captured at 2880x1800 pixels.
        let capture = ScreenSnapshot(imageData: Data(), label: "screen 1", isCursorScreen: true,
                                     displayWidthInPoints: 1440, displayHeightInPoints: 900, displayFrame: screen,
                                     screenshotWidthInPixels: 2880, screenshotHeightInPixels: 1800)
        // AppKit y grows up: a control 40 pt above the bottom is 860 pt from the top.
        let mute = control("Mute: on", CGRect(x: 100, y: 25, width: 40, height: 30))
        #expect(ScreenPointingLane.instantReply(for: mute, captures: [capture]) == "Here's Mute on. [POINT:240,1720:Mute on:screen1]")
        let parsed = PointingTagParser.parse("Here's Mute on. [POINT:240,1720:Mute on:screen1]")
        #expect(parsed.coordinate == CGPoint(x: 240, y: 1720))
        #expect(parsed.screenNumber == 1)
    }

    @Test func theControlListNeverCarriesWhatWasTyped() {
        let capture = ScreenSnapshot(imageData: Data(), label: "screen 1", isCursorScreen: true,
                                     displayWidthInPoints: 1440, displayHeightInPoints: 900, displayFrame: screen,
                                     screenshotWidthInPixels: 1440, screenshotHeightInPixels: 900)
        let typed = AccessibleElement(role: "AXTextField", label: "my secret draft", title: nil, description: nil,
                                      frame: CGRect(x: 10, y: 800, width: 200, height: 24), isEnabled: true, applicationName: "Notes")
        let list = ScreenPointingLane.controlList([typed, control("Send", CGRect(x: 300, y: 800, width: 60, height: 24))],
                                                  captures: [capture])
        #expect(!list.contains("secret"))
        #expect(list == #"#1 button "Send" [300,76,60,24]"#)
    }
}

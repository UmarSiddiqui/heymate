import CoreGraphics
import Foundation
import Testing
@testable import HeyMate

private func control(_ role: String = "AXButton", _ label: String = "Send", value: String? = nil,
                     at frame: CGRect = CGRect(x: 100, y: 200, width: 80, height: 24), token: Int = 1) -> DriveElement {
    DriveElement(token: token, role: role, label: label, value: value, frame: frame, isFocused: false)
}

private func now(_ element: DriveElement, enabled: Bool = true) -> DriveTargetObservation {
    DriveTargetObservation(element, isEnabled: enabled)
}

struct DriveTargetCheckTests {
    @Test func anUntouchedTargetIsSafe() {
        let send = control()
        #expect(DriveTargetCheck.compare(send, with: now(send)) == .unchanged)
        #expect(DriveTargetCheck.compare(send, with: now(send)).isSafeToAct)
    }

    @Test func aFewPointsOfJitterStillCount() {
        let send = control()
        let nudged = control(at: send.frame.offsetBy(dx: 2, dy: -2))
        #expect(DriveTargetCheck.compare(send, with: now(nudged)) == .unchanged)
    }

    @Test func aMoveOfOneRowIsCaught() {
        let send = control()
        let shifted = control(at: send.frame.offsetBy(dx: 0, dy: -24))
        #expect(DriveTargetCheck.compare(send, with: now(shifted)) == .moved(points: 24))
        #expect(!DriveTargetCheck.compare(send, with: now(shifted)).isSafeToAct)
    }

    @Test func goneRelabeledDisabledAndResizedAreAllSkipped() {
        let send = control()
        #expect(DriveTargetCheck.compare(send, with: nil) == .gone)
        #expect(DriveTargetCheck.compare(send, with: now(control("AXLink", "Send"))) == .gone)
        #expect(DriveTargetCheck.compare(send, with: now(control("AXButton", "Delete"))) == .relabeled(to: "Delete"))
        #expect(DriveTargetCheck.compare(send, with: now(send, enabled: false)) == .disabled)
        let wider = control(at: CGRect(x: 90, y: 200, width: 100, height: 24))
        #expect(DriveTargetCheck.compare(send, with: now(wider)) == .resized)
    }

    @Test func aFieldsTextMayChangeButAControlsStateMayNot() {
        let field = control("AXTextField", "To", value: "a")
        #expect(DriveTargetCheck.compare(field, with: now(control("AXTextField", "To", value: "ab"))) == .unchanged)
        let toggle = control("AXCheckBox", "Bold", value: "off")
        #expect(DriveTargetCheck.compare(toggle, with: now(control("AXCheckBox", "Bold", value: "on"))) == .valueChanged)
    }

    @Test func counterpartPrefersTheSameControlNearestWhereItWas() {
        let planned = control()
        let far = control(at: planned.frame.offsetBy(dx: 0, dy: -300), token: 7)
        let near = control(at: planned.frame.offsetBy(dx: 0, dy: -30), token: 8)
        #expect(DriveTargetCheck.counterpart(of: planned, in: [far, near])?.token == 8)
    }

    @Test func counterpartReportsARelabelOnTheSameSpotAndNothingWhenGone() {
        let planned = control()
        let renamed = control("AXButton", "Sent", token: 4)
        #expect(DriveTargetCheck.counterpart(of: planned, in: [renamed])?.token == 4)
        let elsewhere = control("AXButton", "Cancel", at: planned.frame.offsetBy(dx: 200, dy: 0), token: 5)
        #expect(DriveTargetCheck.counterpart(of: planned, in: [elsewhere]) == nil)
    }

    @Test func theSkipReadsPlainlyInTheHistory() {
        let error = DriveTargetChangedError(label: "Send", check: .moved(points: 24))
        #expect(error.localizedDescription == "skipped \"Send\" because it moved 24 points since the window was read")
    }
}

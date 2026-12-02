import CoreGraphics
import Testing
@testable import HeyMate

@MainActor
struct TodayDeckLayoutTests {
    @Test func openSheetPartsItsRowAndDropsRowsBelow() {
        let layout = NotchTodayProposals.clusterSlots(count: 7, width: 1400)
        #expect(layout.perRow == 4)
        let open = 1
        let opened = NotchTodayProposals.openSlots(layout.slots, perRow: layout.perRow, open: open,
                                                   sheetHeight: 360, side: 1)
        let tile = CGFloat(300), sheet = CGFloat(272)
        // The sheet's right edge sits left of the next card's left edge.
        let sheetRight = opened.slots[open].x + tile / 2 - 34 + sheet
        #expect(sheetRight <= opened.slots[open + 1].x - tile / 2)
        // Cards on the other side move away from the sheet, never toward it.
        #expect(opened.slots[0].x < layout.slots[0].x)
        // Rows below clear both the grown card and the sheet.
        #expect(opened.extraHeight > 0)
        #expect(opened.slots[4].y - layout.slots[4].y == opened.extraHeight)
        // With nothing open, nothing moves.
        #expect(NotchTodayProposals.openSlots(layout.slots, perRow: 4, open: nil, sheetHeight: 360, side: 1).slots == layout.slots)
    }
}

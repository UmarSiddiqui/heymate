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

    @Test(arguments: [330, 440, 520, 572, 640, 760, 900, 1_100, 1_284])
    func everyCardAndItsPlanStayInTheWindow(width: Int) {
        let width = CGFloat(width)
        let layout = NotchTodayProposals.clusterSlots(count: 8, width: width)
        #expect(layout.size.width <= width)
        #expect(layout.tileWidth >= 256 && layout.tileWidth <= 300)
        // As many columns as fit: another one would have to squeeze the cards.
        #expect(layout.perRow == 4 || CGFloat(layout.perRow + 1) * 238 + 18 + 12 > width)
        let below = !NotchTodayProposals.planFitsBeside(clusterWidth: layout.size.width, tileWidth: layout.tileWidth, available: width)
        for open in 0..<8 {
            let side: CGFloat = layout.slots[open].x > layout.size.width / 2 ? -1 : 1
            let opened = NotchTodayProposals.openSlots(layout.slots, perRow: layout.perRow, open: open, sheetHeight: 300,
                                                       side: side, tileWidth: layout.tileWidth, planBelow: below)
            let left = (width - layout.size.width) / 2
            for slot in opened.slots {
                #expect(left + slot.x - layout.tileWidth / 2 >= -0.5)
                #expect(left + slot.x + layout.tileWidth / 2 <= width + 0.5)
            }
            if !below {
                let edge = left + opened.slots[open].x + side * (layout.tileWidth / 2 - 40 + 304)
                #expect(edge >= -0.5 && edge <= width + 0.5)
            }
        }
    }

    @Test func aPlanBelowItsCardClearsTheNextRow() {
        let layout = NotchTodayProposals.clusterSlots(count: 4, width: 572)
        #expect(layout.perRow == 2)
        let opened = NotchTodayProposals.openSlots(layout.slots, perRow: 2, open: 0, sheetHeight: 300, side: 1,
                                                   tileWidth: layout.tileWidth, planBelow: true)
        #expect(opened.slots[0] == layout.slots[0] && opened.slots[1] == layout.slots[1])
        let cardTop = layout.slots[0].y - 116
        let sheetBottom = cardTop + 232 + NotchTodayProposals.expandedExtra - 24 + 300
        #expect(opened.slots[2].y - 116 > sheetBottom)
    }
}

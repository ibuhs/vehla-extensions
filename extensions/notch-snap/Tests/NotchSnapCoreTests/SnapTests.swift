import CoreGraphics
import Testing
@testable import NotchSnapCore

@Suite struct LayoutTests {
    // A 1512×982 screen with a 37pt menu bar and no Dock in the way.
    let visible = CGRect(x: 0, y: 0, width: 1512, height: 945)

    @Test func halvesAndThirdsMeetExactly() {
        let size = CGSize(width: 800, height: 600)
        let left = SnapLayout.leftHalf.frame(in: visible, current: size), right = SnapLayout.rightHalf.frame(in: visible, current: size)
        #expect(left == CGRect(x: 0, y: 0, width: 756, height: 945) && left.maxX == right.minX && right.maxX == 1512)
        let thirds = [SnapLayout.leftThird, .centerThird, .rightThird].map { $0.frame(in: visible, current: size) }
        #expect(thirds[0].maxX == thirds[1].minX && thirds[1].maxX == thirds[2].minX && thirds[2].maxX == 1512)
        #expect(SnapLayout.leftTwoThirds.frame(in: visible, current: size).maxX == thirds[1].maxX)
    }

    @Test func quartersAndTopUseTheTopOfTheScreen() {
        let size = CGSize(width: 1, height: 1)
        #expect(SnapLayout.topLeft.frame(in: visible, current: size) == CGRect(x: 0, y: 473, width: 756, height: 472))
        #expect(SnapLayout.bottomRight.frame(in: visible, current: size) == CGRect(x: 756, y: 0, width: 756, height: 473))
        #expect(SnapLayout.topHalf.frame(in: visible, current: size).maxY == 945)
        #expect(SnapLayout.bottomHalf.frame(in: visible, current: size) == CGRect(x: 0, y: 0, width: 1512, height: 473))
        #expect(SnapLayout.maximize.frame(in: visible, current: size) == visible)
    }

    @Test func centerKeepsTheSizeWhenItFits() {
        #expect(SnapLayout.center.frame(in: visible, current: CGSize(width: 800, height: 600)) == CGRect(x: 356, y: 173, width: 800, height: 600))
        #expect(SnapLayout.center.frame(in: visible, current: CGSize(width: 5000, height: 5000)) == visible)
    }

    @Test func worksOnASecondScreenWithADock() {
        let side = CGRect(x: 1512, y: 70, width: 1920, height: 1010)
        let f = SnapLayout.rightHalf.frame(in: side, current: .zero)
        #expect(f == CGRect(x: 2472, y: 70, width: 960, height: 1010))
    }
}

@Suite struct GeometryTests {
    let geometry = PickerGeometry(notchHeight: 37)
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    @Test func coordinatesFlip() {
        let r = CGRect(x: 10, y: 100, width: 300, height: 200)
        #expect(Flip.toAX(r, mainHeight: 982) == CGRect(x: 10, y: 682, width: 300, height: 200))
        #expect(Flip.fromAX(Flip.toAX(r, mainHeight: 982), mainHeight: 982) == r)
        #expect(Flip.pointToAX(CGPoint(x: 5, y: 982), mainHeight: 982) == CGPoint(x: 5, y: 0))
    }

    @Test func everyChoiceCanBeHitAndNothingOverlaps() {
        let panel = geometry.frame(on: screen)
        #expect(panel.maxY == screen.maxY && abs(panel.midX - screen.midX) < 1)
        for (layout, rect) in geometry.tiles {
            let centre = CGPoint(x: panel.minX + rect.midX, y: panel.maxY - rect.midY)
            #expect(geometry.layout(at: centre, panel: panel) == layout)
        }
        let rects = geometry.tiles.map(\.rect)
        for i in rects.indices { for j in rects.indices where i < j { #expect(!rects[i].intersects(rects[j])) } }
        #expect(geometry.layout(at: CGPoint(x: panel.midX, y: panel.maxY - 5), panel: panel) == nil)   // the notch itself
        #expect(geometry.tiles.allSatisfy { CGRect(origin: .zero, size: geometry.size).contains($0.rect) })
    }

    @Test func opensOnlyNearTheTopMiddle() {
        let trigger = geometry.trigger(on: screen)
        #expect(trigger.contains(CGPoint(x: 756, y: 960)))
        #expect(!trigger.contains(CGPoint(x: 100, y: 960)))
        #expect(!trigger.contains(CGPoint(x: 756, y: 800)))
    }
}

@Suite struct GroupTests {
    @Test func everyLayoutAppearsOnceInAGroup() {
        let listed = SnapLayout.groups.flatMap { $0.rows.flatMap { $0 } }
        #expect(listed.count == SnapLayout.allCases.count && Set(listed) == Set(SnapLayout.allCases))
    }

    @Test func quartersSitWhereTheyLand() {
        let tiles = Dictionary(uniqueKeysWithValues: PickerGeometry(notchHeight: 37).tiles.map { ($0.layout, $0.rect) })
        let tl = tiles[.topLeft]!, tr = tiles[.topRight]!, bl = tiles[.bottomLeft]!, br = tiles[.bottomRight]!
        #expect(tl.minX < tr.minX && tl.minY == tr.minY && bl.minY > tl.minY && bl.minX == tl.minX && br.minX == tr.minX)
        #expect(tiles[.leftHalf]!.minX < tiles[.rightHalf]!.minX && tiles[.topHalf]!.minY > tiles[.leftHalf]!.minY && tiles[.topHalf]!.minX < tiles[.bottomHalf]!.minX)
        // The two-thirds row spans the same width as the thirds above it.
        #expect(tiles[.leftTwoThirds]!.minX == tiles[.leftThird]!.minX && tiles[.rightTwoThirds]!.maxX == tiles[.rightThird]!.maxX)
    }

    @Test func tilesStayInsideTheirGroupAndGroupsInsideThePanel() {
        let g = PickerGeometry(notchHeight: 37)
        let panel = CGRect(origin: .zero, size: g.size)
        for (group, card) in g.groups {
            #expect(panel.contains(card))
            for layout in group.rows.flatMap({ $0 }) {
                #expect(card.contains(g.tiles.first { $0.layout == layout }!.rect))
            }
        }
    }
}

@Suite struct DragTests {
    let trigger = CGRect(x: 600, y: 900, width: 300, height: 82)
    let keep = CGRect(x: 450, y: 760, width: 600, height: 240)

    @Test func opensOnlyForAWindowBeingDragged() {
        var t = DragTracker()
        t.down(at: CGPoint(x: 700, y: 500))
        #expect(t.moved(to: CGPoint(x: 700, y: 950), trigger: trigger, keepOpen: keep) == .none)   // not a window
        t.down(at: CGPoint(x: 700, y: 500)); t.grabbedWindow()
        #expect(t.moved(to: CGPoint(x: 705, y: 505), trigger: trigger, keepOpen: keep) == .none)   // barely moved
        #expect(t.moved(to: CGPoint(x: 700, y: 950), trigger: trigger, keepOpen: keep) == .open)
        #expect(t.moved(to: CGPoint(x: 500, y: 800), trigger: trigger, keepOpen: keep) == .none)   // still close
        #expect(t.moved(to: CGPoint(x: 700, y: 300), trigger: trigger, keepOpen: keep) == .close)
        #expect(t.moved(to: CGPoint(x: 700, y: 950), trigger: trigger, keepOpen: keep) == .open)
        let wasOpen = t.up()
        #expect(wasOpen && !t.isOpen && t.start == nil)
        let again = t.up()
        #expect(!again)
    }
}

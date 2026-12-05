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

@Suite struct DisplayTests {
    // A MacBook (main) with an external display above it, one to its left, and a portrait one to its right.
    let macbook = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let above = CGRect(x: -200, y: 982, width: 2560, height: 1440)
    let left = CGRect(x: -1920, y: -300, width: 1920, height: 1080)
    let right = CGRect(x: 1512, y: -500, width: 1440, height: 1400)
    var screens: [CGRect] { [macbook, above, left, right] }

    @Test func pointsOnATopEdgeBelongToThatScreen() {
        #expect(ScreenFinder.index(of: CGPoint(x: 700, y: 982), in: [macbook]) == 0)
        #expect(ScreenFinder.index(of: CGPoint(x: 2000, y: 900), in: screens) == 3)
        #expect(ScreenFinder.index(of: CGPoint(x: -100, y: 2422), in: screens) == 1)
        #expect(ScreenFinder.index(of: CGPoint(x: -1000, y: 500), in: screens) == 2)
        // Just outside every screen: the nearest, within a few points.
        #expect(ScreenFinder.index(of: CGPoint(x: 700, y: 984), in: [macbook]) == 0)
        #expect(ScreenFinder.index(of: CGPoint(x: 700, y: 1100), in: [macbook]) == nil)
    }

    @Test func knowsWhenAnotherScreenIsAbove() {
        let geometry = PickerGeometry(notchHeight: 37)
        #expect(ScreenFinder.hasScreenAbove(geometry.trigger(on: macbook), of: macbook, in: screens))
        #expect(!ScreenFinder.hasScreenAbove(geometry.trigger(on: macbook), of: macbook, in: [macbook, left, right]))
        #expect(!ScreenFinder.hasScreenAbove(geometry.trigger(on: above), of: above, in: screens))
    }

    @Test func pickerStaysOnAnyScreen() {
        let geometry = PickerGeometry(notchHeight: 24)
        for screen in screens + [CGRect(x: 0, y: 0, width: 500, height: 400), CGRect(x: -800, y: 0, width: 600, height: 400)] {
            let frame = geometry.frame(on: screen)
            #expect(frame.maxY == screen.maxY)
            #expect(frame.minX >= screen.minX)
            if screen.width >= frame.width { #expect(frame.maxX <= screen.maxX) }
        }
        // Centred when it fits.
        let frame = geometry.frame(on: left)
        #expect(abs(frame.midX - left.midX) <= 1)
    }

    @Test func accessibilityCoordinatesOnEveryScreen() {
        // Accessibility counts down from the main screen's top, so a screen above has negative y.
        let main = macbook.height
        let top = Flip.toAX(SnapLayout.topHalf.frame(in: above, current: .zero), mainHeight: main)
        #expect(top.minY == -1440 && top.minX == -200)
        let low = Flip.toAX(SnapLayout.bottomHalf.frame(in: right, current: .zero), mainHeight: main)
        #expect(low.maxY == main + 500)
        for screen in screens {
            let ax = Flip.toAX(screen, mainHeight: main)
            #expect(Flip.fromAX(ax, mainHeight: main) == screen)
        }
    }

    @Test func dragCarriesOnAcrossScreens() {
        var tracker = DragTracker()
        let geometry = PickerGeometry(notchHeight: 37)
        tracker.down(at: CGPoint(x: 700, y: 600))
        tracker.grabbedWindow()
        // Passing the MacBook's Notch on the way up to the display above.
        let trigger = geometry.trigger(on: macbook)
        #expect(tracker.moved(to: CGPoint(x: 756, y: 970), trigger: trigger, keepOpen: geometry.keepOpen(geometry.frame(on: macbook))) == .open)
        tracker.screenChanged()
        #expect(!tracker.isOpen && tracker.onTitleBar && tracker.start != nil)
        // Under the top display's Notch it opens again, without a new click.
        let topTrigger = geometry.trigger(on: above)
        #expect(tracker.moved(to: CGPoint(x: above.midX, y: above.maxY - 10), trigger: topTrigger,
                              keepOpen: geometry.keepOpen(geometry.frame(on: above))) == .open)
    }
}

@Suite struct FitTests {
    // Accessibility-style coordinates: y grows downwards; a 37pt menu bar.
    let visible = CGRect(x: 0, y: 37, width: 1512, height: 945)

    @Test func tooBigForTheLayoutStaysAgainstItsEdges() {
        let right = CGRect(x: 1008, y: 37, width: 504, height: 945)   // right third
        let placed = SnapFit.place(CGSize(width: 700, height: 945), target: right, visible: visible)
        #expect(placed.maxX == visible.maxX && placed.minY == 37)
        let topLeft = CGRect(x: 0, y: 37, width: 756, height: 472)
        let tl = SnapFit.place(CGSize(width: 900, height: 600), target: topLeft, visible: visible)
        #expect(tl.minX == 0 && tl.minY == 37)
        let bottomRight = CGRect(x: 756, y: 509, width: 756, height: 473)
        let br = SnapFit.place(CGSize(width: 900, height: 600), target: bottomRight, visible: visible)
        #expect(br.maxX == visible.maxX && br.maxY == visible.maxY)
    }

    @Test func middleLayoutsStayCentredAndOnScreen() {
        let center = CGRect(x: 504, y: 37, width: 504, height: 945)
        let placed = SnapFit.place(CGSize(width: 800, height: 945), target: center, visible: visible)
        #expect(abs(placed.midX - center.midX) <= 1 && visible.contains(placed))
        // Bigger than the whole screen: starts at its top left rather than off screen.
        let huge = SnapFit.place(CGSize(width: 2000, height: 1200), target: center, visible: visible)
        #expect(huge.origin == CGPoint(x: 0, y: 37))
    }

    @Test func closeAllowsRounding() {
        #expect(SnapFit.close(CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 1, y: 2, width: 101, height: 98)))
        #expect(!SnapFit.close(CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 0, y: 0, width: 110, height: 100)))
    }
}

@Suite struct RetryTests {
    @Test func aFailedOpenIsTriedAgainOnTheNextMovement() {
        let trigger = CGRect(x: 600, y: 900, width: 554, height: 82)
        let keep = CGRect(x: 560, y: 760, width: 634, height: 263)
        var t = DragTracker()
        t.down(at: CGPoint(x: 700, y: 500)); t.grabbedWindow()
        #expect(t.moved(to: CGPoint(x: 700, y: 950), trigger: trigger, keepOpen: keep) == .open)
        // The window hadn't moved yet when it was checked.
        t.openFailed()
        #expect(t.moved(to: CGPoint(x: 702, y: 952), trigger: trigger, keepOpen: keep) == .open)
    }

    @Test func triggerSpansThePanelOnAWideDisplay() {
        let ultrawide = CGRect(x: -876, y: -1440, width: 3440, height: 1440)
        let geometry = PickerGeometry(notchHeight: 30)
        let trigger = geometry.trigger(on: ultrawide)
        #expect(trigger.width == geometry.size.width)
        #expect(abs(trigger.midX - ultrawide.midX) < 1 && trigger.maxY == ultrawide.maxY)
    }
}

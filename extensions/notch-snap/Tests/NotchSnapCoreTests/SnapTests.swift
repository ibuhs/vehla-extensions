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

@Suite struct DockTests {
    // Top-left coordinates, like the window server: a 1512×982 display with a 33 pt menu bar.
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let visible = CGRect(x: 0, y: 33, width: 1512, height: 949)

    @Test func measuresACentredFloatingDock() {
        // A dock 600 pt wide, 8 pt above the bottom edge, 58 pt tall.
        let reach = DockScan.reach(limit: 300) { along, depth in
            abs(along - 0.5) * 1512 < 300 && depth >= 8 && depth <= 66
        }
        // To its exact edge, with no gap: dock apps like DockDoor stretch windows that stop short of them.
        #expect(reach == 66)
    }

    @Test func noDockOrOnlyAHotZoneTakesNoSpace() {
        #expect(DockScan.reach(limit: 300) { _, _ in false } == 0)
        // A 12 pt strip along the edge that shows a hidden dock when the pointer touches it.
        #expect(DockScan.reach(limit: 300) { _, depth in depth <= 12 } == 0)
    }

    @Test func aWindowAboveTheDockDoesntCount() {
        // The dock catches the pointer up to 60 pt; above a gap, another of the app's windows does too.
        let reach = DockScan.reach(limit: 300) { _, depth in depth <= 60 || (depth >= 120 && depth <= 200) }
        #expect(reach < 120)
    }

    @Test func aDockSizedWindowIsMeasuredByWhatItHolds() {
        // Vehla's Doki Dock: a 512×52 bar 6 pt above the bottom, inside a taller window.
        let bar = CGRect(x: 500, y: 924, width: 512, height: 52)
        #expect(DockScan.insets(for: bar, on: screen) == EdgeInsets(bottom: 58))
        // A dock down the left side.
        #expect(DockScan.insets(for: CGRect(x: 4, y: 300, width: 60, height: 400), on: screen) == EdgeInsets(left: 64))
        #expect(DockScan.insets(for: CGRect(x: 1452, y: 300, width: 60, height: 400), on: screen) == EdgeInsets(right: 60))
        // Floating in the middle of the screen, or too big to be a dock: not a dock.
        #expect(DockScan.insets(for: CGRect(x: 500, y: 400, width: 512, height: 52), on: screen) == .none)
        #expect(DockScan.insets(for: CGRect(x: 0, y: 500, width: 1512, height: 482), on: screen) == .none)
        #expect(DockScan.combine(EdgeInsets(bottom: 62), EdgeInsets(bottom: 70, left: 10)) == EdgeInsets(bottom: 70, left: 10))
    }

    @Test func usableAreaLeavesRoomForDocks() {
        let bottom = DockScan.usable(visible, screen: screen, insets: EdgeInsets(bottom: 66))
        #expect(bottom == CGRect(x: 0, y: 33, width: 1512, height: 883))
        let side = DockScan.usable(visible, screen: screen, insets: EdgeInsets(left: 80))
        #expect(side.minX == 80 && side.maxX == 1512 && side.height == 949)
        // macOS's own Dock is already outside `visible`; a dock app over the same place doesn't take it twice.
        let withAppleDock = CGRect(x: 0, y: 33, width: 1512, height: 880)
        #expect(DockScan.usable(withAppleDock, screen: screen, insets: EdgeInsets(bottom: 66)).maxY == 913)
        // Nonsense measurements are ignored rather than squeezing windows.
        #expect(DockScan.usable(visible, screen: screen, insets: EdgeInsets(bottom: 700)) == visible)
    }
}

@Suite struct DockShapeTests {
    let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let ultrawide = CGRect(x: -876, y: 982, width: 3440, height: 1440)   // below the laptop, top-left coordinates

    @Test func docksOfAnySizeAreRecognised() {
        // Doki as it is on the laptop: 512×106.
        #expect(DockScan.classify(CGRect(x: 500, y: 876, width: 512, height: 106), on: laptop) == .dockSized([.bottom]))
        // A three-app dock on the ultrawide: 150 pt of a 3440 pt edge.
        let short = CGRect(x: ultrawide.midX - 75, y: ultrawide.maxY - 106, width: 150, height: 106)
        #expect(DockScan.classify(short, on: ultrawide) == .dockSized([.bottom]))
        // Docks down either side, short or long.
        #expect(DockScan.classify(CGRect(x: 0, y: 400, width: 70, height: 180), on: laptop) == .dockSized([.left]))
        #expect(DockScan.classify(CGRect(x: 1442, y: 100, width: 70, height: 800), on: laptop) == .dockSized([.right]))
        #expect(DockScan.classify(CGRect(x: ultrawide.maxX - 70, y: ultrawide.midY - 60, width: 70, height: 120), on: ultrawide) == .dockSized([.right]))
        // A full-width bar, and a dock floating a little above the edge.
        #expect(DockScan.classify(CGRect(x: 0, y: 920, width: 1512, height: 62), on: laptop) == .dockSized([.bottom]))
        #expect(DockScan.classify(CGRect(x: 600, y: 900, width: 300, height: 60), on: laptop) == .dockSized([.bottom]))
    }

    @Test func screenSizedWindowsAreScannedOnTheirEdges() {
        // DockDoor: as big as the screen under the menu bar.
        #expect(DockScan.classify(CGRect(x: 0, y: 33, width: 1512, height: 949), on: laptop) == .screenSized([.bottom, .left, .right]))
    }

    @Test func otherFloatingThingsAreNotDocks() {
        // Edge tabs and a small badge (MacRelay, Clop), a hot-zone strip, a corner mini player, a floating panel.
        #expect(DockScan.classify(CGRect(x: 0, y: 447, width: 10, height: 120), on: laptop) == .none)
        #expect(DockScan.classify(CGRect(x: 1492, y: 906, width: 20, height: 72), on: laptop) == .none)
        #expect(DockScan.classify(CGRect(x: 0, y: 970, width: 1512, height: 12), on: laptop) == .none)
        #expect(DockScan.classify(CGRect(x: 1100, y: 880, width: 400, height: 90), on: laptop) == .none)
        #expect(DockScan.classify(CGRect(x: 500, y: 300, width: 500, height: 300), on: laptop) == .none)
        // Vehla's open Notch: big, but against the top.
        #expect(DockScan.classify(CGRect(x: 416, y: 0, width: 680, height: 780), on: laptop) == .none)
    }
}

@Suite struct TopStripTests {
    let visible = CGRect(x: 0, y: 33, width: 1512, height: 949)

    @Test func learnsAStripMacOSHoldsWindowsBelow() {
        let goal = CGRect(x: 0, y: 33, width: 756, height: 949)
        let placed = CGRect(x: 0, y: 58, width: 756, height: 924)
        #expect(TopStrip.learnable(goal: goal, placed: placed, area: visible, visible: visible) == 25)
    }

    @Test func anAppThatIgnoredTheMoveTeachesNothing() {
        // Dia, straight after its own drag: new size, but left where it was dropped.
        let goal = CGRect(x: 0, y: 33, width: 1512, height: 474)
        let placed = CGRect(x: 821, y: 87, width: 1512, height: 474)
        #expect(TopStrip.learnable(goal: goal, placed: placed, area: visible, visible: visible) == nil)
    }

    @Test func neverMoreThanAMenuBar() {
        let goal = CGRect(x: 0, y: 33, width: 756, height: 949)
        let placed = CGRect(x: 0, y: 97, width: 756, height: 885)
        #expect(TopStrip.learnable(goal: goal, placed: placed, area: visible, visible: visible) == nil)
    }

    @Test func onlyLayoutsAgainstTheTop() {
        let goal = CGRect(x: 0, y: 507, width: 1512, height: 475)
        let placed = CGRect(x: 0, y: 530, width: 1512, height: 475)
        #expect(TopStrip.learnable(goal: goal, placed: placed, area: visible, visible: visible) == nil)
    }

    @Test func aWindowThatLandedTeachesNothing() {
        let goal = CGRect(x: 0, y: 33, width: 756, height: 949)
        #expect(TopStrip.learnable(goal: goal, placed: goal, area: visible, visible: visible) == nil)
    }
}

@Suite struct SettleTests {
    let before = CGRect(x: 821, y: 87, width: 756, height: 949)
    let target = CGRect(x: 0, y: 33, width: 1512, height: 474)

    @Test func aMoveTheAppIgnoredIsTriedAgain() {
        // Dia: took the size, stayed where it was dropped.
        #expect(SnapFit.ignored(CGRect(x: 821, y: 87, width: 1512, height: 474), before: before, target: target, resize: true))
        // Moved, but kept its old size.
        #expect(SnapFit.ignored(CGRect(x: 0, y: 33, width: 756, height: 949), before: before, target: target, resize: true))
    }

    @Test func anAppsOwnSizeIsLeftAlone() {
        // A terminal rounding to whole rows, or a dock app nudging it up a few points: not tried again.
        #expect(!SnapFit.ignored(CGRect(x: 0, y: 33, width: 1512, height: 468), before: before, target: target, resize: true))
        #expect(!SnapFit.ignored(CGRect(x: 0, y: 29, width: 1512, height: 474), before: before, target: target, resize: true))
        // A window that can't be resized isn't asked again about its size.
        #expect(!SnapFit.ignored(CGRect(x: 0, y: 33, width: 756, height: 949), before: before, target: target, resize: false))
    }

    @Test func onlyAWindowBackWhereItWasDroppedIsPutBack() {
        let wanted = CGRect(x: 0, y: 33, width: 756, height: 883)
        let dropped = CGRect(x: 600, y: 90, width: 756, height: 883)
        #expect(SnapFit.slidBack(CGRect(x: 604, y: 92, width: 756, height: 883), placed: wanted, wanted: wanted, dropped: dropped))
        // A dock app moving it up a few points.
        #expect(!SnapFit.slidBack(CGRect(x: 0, y: 27, width: 756, height: 883), placed: wanted, wanted: wanted, dropped: dropped))
    }
}

@Suite struct WatchTests {
    let placed = CGRect(x: 0, y: 470, width: 1512, height: 446)

    @Test func anAppSettlingOnItsOwnSizeIsLeftAlone() {
        // Dia, half a second after a snap: 4 points taller. Putting it back made the window bob up and down.
        #expect(!SnapFit.grewBack(CGRect(x: 0, y: 470, width: 1512, height: 450), placed: placed))
        #expect(!SnapFit.grewBack(CGRect(x: 0, y: 470, width: 1512, height: 463), placed: placed))
    }

    @Test func macOSFillingTheScreenIsUndone() {
        #expect(SnapFit.grewBack(CGRect(x: 0, y: 33, width: 1512, height: 949), placed: placed))
    }
}


@Suite struct InsideTests {
    let area = CGRect(x: 0, y: 33, width: 1512, height: 887)   // above a dock that starts at 920

    @Test func aWindowTwoPointsOverTheDockIsMovedUp() {
        // Dia's minimum height leaves a bottom half 2 pt taller than asked.
        #expect(SnapFit.inside(CGRect(x: 0, y: 476, width: 1512, height: 446), area) == CGRect(x: 0, y: 474, width: 1512, height: 446))
    }

    @Test func aWindowInsideOrTooBigIsLeftAlone() {
        #expect(SnapFit.inside(CGRect(x: 0, y: 476, width: 1512, height: 444), area) == nil)
        #expect(SnapFit.inside(CGRect(x: 0, y: 33, width: 1512, height: 949), area) == nil)
    }
}

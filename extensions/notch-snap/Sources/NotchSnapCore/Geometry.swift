import CoreGraphics

/// Accessibility uses screen coordinates with the origin at the top left of the main screen; AppKit uses the
/// bottom left. `mainHeight` is the main screen's full height.
public enum Flip {
    public static func toAX(_ rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }
    public static func fromAX(_ rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }
    public static func pointToAX(_ point: CGPoint, mainHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainHeight - point.y)
    }
}

/// The picker's size and where each choice sits, shared by the drawing and the hit test so they can't disagree.
public struct PickerGeometry: Equatable, Sendable {
    public static let tile = CGSize(width: 46, height: 30)
    public static let gap: CGFloat = 5
    public static let groupGap: CGFloat = 10
    public static let groupPadding: CGFloat = 8
    public static let groupTitle: CGFloat = 16
    public static let side: CGFloat = 22
    /// The outward curve where the panel meets the top of the screen, like Vehla's open Notch.
    public static let shoulder: CGFloat = 14
    public static let grabber: CGFloat = 12
    public static let labelHeight: CGFloat = 22
    public static let bottom: CGFloat = 10
    /// Kept for the hit test's forgiving edges.
    public static var spacing: CGFloat { gap }

    /// Height of the camera housing (or menu bar) the panel grows out of.
    public let notchHeight: CGFloat

    public init(notchHeight: CGFloat) { self.notchHeight = max(24, notchHeight) }

    private static func innerWidth(_ group: SnapGroup) -> CGFloat {
        CGFloat(group.columns) * tile.width + CGFloat(group.columns - 1) * gap
    }
    private static var rowsHeight: CGFloat {
        let rows = CGFloat(SnapLayout.groups.map(\.rows.count).max() ?? 0)
        return rows * tile.height + (rows - 1) * gap
    }
    private var groupsTop: CGFloat { notchHeight + 10 }

    /// Each group's card, with the origin at the panel's top left.
    public var groups: [(group: SnapGroup, rect: CGRect)] {
        var x = Self.shoulder + Self.side
        return SnapLayout.groups.map { group in
            let rect = CGRect(x: x, y: groupsTop, width: Self.innerWidth(group) + Self.groupPadding * 2,
                              height: Self.groupTitle + Self.rowsHeight + Self.groupPadding * 2)
            x = rect.maxX + Self.groupGap
            return (group, rect)
        }
    }

    public var size: CGSize {
        let last = groups.last?.rect ?? .zero
        return CGSize(width: last.maxX + Self.side + Self.shoulder,
                      height: last.maxY + 2 + Self.labelHeight + Self.grabber + Self.bottom)
    }

    /// Each choice's box, with the origin at the panel's top left.
    public var tiles: [(layout: SnapLayout, rect: CGRect)] {
        var out: [(SnapLayout, CGRect)] = []
        for (group, card) in groups {
            let width = Self.innerWidth(group)
            for (row, layouts) in group.rows.enumerated() {
                let count = CGFloat(layouts.count)
                let each = (width - (count - 1) * Self.gap) / count
                for (column, layout) in layouts.enumerated() {
                    out.append((layout, CGRect(
                        x: card.minX + Self.groupPadding + CGFloat(column) * (each + Self.gap),
                        y: card.minY + Self.groupPadding + Self.groupTitle + CGFloat(row) * (Self.tile.height + Self.gap),
                        width: each, height: Self.tile.height)))
                }
            }
        }
        return out
    }

    /// The panel on a screen: centred, hanging from the top edge, and never past the screen's sides.
    public func frame(on screen: CGRect) -> CGRect {
        let x = min(max((screen.midX - size.width / 2).rounded(), screen.minX), max(screen.minX, screen.maxX - size.width))
        return CGRect(x: x, y: screen.maxY - size.height, width: size.width, height: size.height)
    }

    /// The choice under a point in screen coordinates. Boxes are a little forgiving at their edges.
    public func layout(at point: CGPoint, panel: CGRect) -> SnapLayout? {
        let local = CGPoint(x: point.x - panel.minX, y: panel.maxY - point.y)
        let slack = Self.spacing / 2
        return tiles.first { $0.rect.insetBy(dx: -slack, dy: -slack).contains(local) }?.layout
    }

    /// Where carrying a window opens the picker: near the top of the screen, below the camera.
    public func trigger(on screen: CGRect) -> CGRect {
        // As wide as the panel, so the pointer doesn't have to find a narrow spot on a wide display.
        let width = size.width
        return CGRect(x: screen.midX - width / 2, y: screen.maxY - notchHeight - 28, width: width, height: notchHeight + 28)
    }

    /// Once open, the picker stays while the pointer is over it or close by.
    public func keepOpen(_ panel: CGRect) -> CGRect { panel.insetBy(dx: -40, dy: -40) }
}

/// The drag, step by step, kept apart from the system so it can be tested.
public struct DragTracker: Equatable, Sendable {
    public enum Step: Equatable, Sendable { case none, open, close }

    public private(set) var start: CGPoint?
    /// The mouse went down on a window's title bar, so moving it means moving the window.
    public private(set) var onTitleBar = false
    public private(set) var isOpen = false

    public init() {}

    public mutating func down(at point: CGPoint) { self = DragTracker(); start = point }
    public mutating func grabbedWindow() { onTitleBar = true }

    public mutating func moved(to point: CGPoint, trigger: CGRect, keepOpen: CGRect) -> Step {
        guard let start, onTitleBar, hypot(point.x - start.x, point.y - start.y) > 12 else { return .none }
        if !isOpen, trigger.contains(point) { isOpen = true; return .open }
        if isOpen, !keepOpen.contains(point) { isOpen = false; return .close }
        return .none
    }

    /// The pointer crossed onto another screen with the window: the picker on the old screen closes, but the drag
    /// goes on, so it can open again under the new screen's Notch.
    public mutating func screenChanged() { isOpen = false }

    /// Opening didn't happen (the window hadn't moved yet, or the pointer was only passing): try again on the next
    /// movement instead of waiting for the pointer to leave and come back.
    public mutating func openFailed() { isOpen = false }

    public mutating func up() -> Bool {
        let wasOpen = isOpen
        self = DragTracker()
        return wasOpen
    }
}

/// Which screen a point is on. The pointer can sit exactly on a screen's top edge (where the picker opens), which
/// a plain `contains` leaves out, so edges count and a point just outside every screen goes to the nearest one.
public enum ScreenFinder {
    public static func index(of point: CGPoint, in frames: [CGRect]) -> Int? {
        if let i = frames.firstIndex(where: { point.x >= $0.minX && point.x < $0.maxX && point.y >= $0.minY && point.y <= $0.maxY }) {
            return i
        }
        let near = frames.enumerated().map { ($0.offset, distance(point, $0.element)) }.min { $0.1 < $1.1 }
        guard let near, near.1 <= 4 else { return nil }
        return near.0
    }

    /// Whether another screen sits right above `area` of `screen`, so the pointer can carry on upwards through it.
    public static func hasScreenAbove(_ area: CGRect, of screen: CGRect, in frames: [CGRect]) -> Bool {
        let strip = CGRect(x: area.minX, y: screen.maxY, width: area.width, height: 2)
        return frames.contains { $0 != screen && $0.intersects(strip) }
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }
}

/// Where a window goes when it won't take the size asked for (most apps have a minimum size): kept against the
/// same screen edges as the layout and inside the usable area, instead of hanging off the screen. Works in either
/// coordinate system, as long as all three rectangles use the same one.
public enum SnapFit {
    public static func place(_ size: CGSize, target: CGRect, visible: CGRect) -> CGRect {
        func axis(_ length: CGFloat, _ lo: CGFloat, _ hi: CGFloat, _ vlo: CGFloat, _ vhi: CGFloat) -> CGFloat {
            let start: CGFloat
            if abs(lo - vlo) < 1, abs(hi - vhi) >= 1 { start = vlo }
            else if abs(hi - vhi) < 1, abs(lo - vlo) >= 1 { start = vhi - length }
            else { start = (lo + hi) / 2 - length / 2 }
            // Inside the usable area when it fits; otherwise from its top or left edge.
            return length >= vhi - vlo ? vlo : min(max(start, vlo), vhi - length)
        }
        return CGRect(x: axis(size.width, target.minX, target.maxX, visible.minX, visible.maxX).rounded(),
                      y: axis(size.height, target.minY, target.maxY, visible.minY, visible.maxY).rounded(),
                      width: size.width, height: size.height)
    }

    /// The app plainly ignored a move or resize: the window is still where (or the size) it was, though the target
    /// is somewhere (or something) else. Only then is the move worth trying again.
    public static func ignored(_ now: CGRect, before: CGRect, target: CGRect, resize: Bool, slack: CGFloat = 3) -> Bool {
        func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= slack }
        let stayed = same(now.minX, before.minX) && same(now.minY, before.minY)
        let asked = !same(target.minX, before.minX) || !same(target.minY, before.minY)
        let kept = same(now.width, before.width) && same(now.height, before.height)
        let askedSize = !same(target.width, before.width) || !same(target.height, before.height)
        return (stayed && asked) || (resize && kept && askedSize)
    }

    /// How much bigger a window has to get after landing before it's put back. macOS's fill or an app restoring its
    /// old size are far more; an app settling on its own size is a few points, a terminal row under this.
    public static let growthToUndo: CGFloat = 24

    /// Clearly bigger than where it landed: something undid the layout.
    public static func grewBack(_ now: CGRect, placed: CGRect) -> Bool {
        now.width > placed.width + growthToUndo || now.height > placed.height + growthToUndo
    }

    /// The same frame moved just inside `area` when it pokes over an edge, or nil when it's inside already or too
    /// big to fit.
    public static func inside(_ frame: CGRect, _ area: CGRect) -> CGRect? {
        guard frame.width <= area.width + 0.5, frame.height <= area.height + 0.5 else { return nil }
        let x = min(max(frame.minX, area.minX), area.maxX - frame.width)
        let y = min(max(frame.minY, area.minY), area.maxY - frame.height)
        guard abs(x - frame.minX) > 0.5 || abs(y - frame.minY) > 0.5 else { return nil }
        return CGRect(x: x.rounded(.up), y: y.rounded(.down), width: frame.width, height: frame.height)
    }

    /// A window that had landed and then went back to where it was dropped, at the same size: an app finishing
    /// its own drag. A small nudge (a dock app moving it off its dock) isn't this.
    public static func slidBack(_ now: CGRect, placed: CGRect, wanted: CGRect, dropped: CGRect) -> Bool {
        close(placed, wanted, within: 3) && !close(now, placed, within: 3)
            && abs(now.width - placed.width) <= 3 && abs(now.height - placed.height) <= 3
            && abs(now.minX - dropped.minX) <= 12 && abs(now.minY - dropped.minY) <= 12
    }

    /// Two frames the same to within a point or two (apps round sizes to their own steps).
    public static func close(_ a: CGRect, _ b: CGRect, within slack: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= slack && abs(a.minY - b.minY) <= slack
            && abs(a.width - b.width) <= slack && abs(a.height - b.height) <= slack
    }
}

/// Some displays report their whole height as usable while macOS keeps windows below a menu bar there. That strip
/// is learnt from a window macOS held lower than asked, but only when the app clearly did everything else it was
/// asked: an app that ignores a move (some do straight after their own drag ends) must not teach a false strip,
/// which would then push every window on that display down.
public enum TopStrip {
    /// Never more than a menu bar, with or without a camera housing.
    public static let maximum: CGFloat = 50

    public static func learnable(goal: CGRect, placed: CGRect, area: CGRect, visible: CGRect) -> CGFloat? {
        // Only layouts against the top of the usable area say anything about it.
        guard abs(goal.minY - area.minY) < 1 else { return nil }
        // The app took the move sideways and the new width, so it was only held down, not ignoring the move.
        guard abs(placed.minX - goal.minX) < 2, abs(placed.width - goal.width) < 3 else { return nil }
        let strip = (placed.minY - visible.minY).rounded()
        guard placed.minY > area.minY + 1, strip > 0, strip <= maximum else { return nil }
        return strip
    }
}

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

    /// The panel on a screen: centred, hanging from the top edge.
    public func frame(on screen: CGRect) -> CGRect {
        CGRect(x: (screen.midX - size.width / 2).rounded(), y: screen.maxY - size.height, width: size.width, height: size.height)
    }

    /// The choice under a point in screen coordinates. Boxes are a little forgiving at their edges.
    public func layout(at point: CGPoint, panel: CGRect) -> SnapLayout? {
        let local = CGPoint(x: point.x - panel.minX, y: panel.maxY - point.y)
        let slack = Self.spacing / 2
        return tiles.first { $0.rect.insetBy(dx: -slack, dy: -slack).contains(local) }?.layout
    }

    /// Where carrying a window opens the picker: near the top of the screen, below the camera.
    public func trigger(on screen: CGRect) -> CGRect {
        let width = min(size.width, 360)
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

    public mutating func up() -> Bool {
        let wasOpen = isOpen
        self = DragTracker()
        return wasOpen
    }
}

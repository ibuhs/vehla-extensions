import CoreGraphics

/// Where a window can go. Frames are in screen coordinates with the origin at the bottom left (AppKit's).
public enum SnapLayout: String, CaseIterable, Sendable {
    case leftHalf, rightHalf, leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds
    case topLeft, topRight, bottomLeft, bottomRight, topHalf, bottomHalf, maximize, center

    public var title: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .leftThird: return "Left Third"
        case .centerThird: return "Center Third"
        case .rightThird: return "Right Third"
        case .leftTwoThirds: return "Left Two Thirds"
        case .rightTwoThirds: return "Right Two Thirds"
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .maximize: return "Full Screen"
        case .center: return "Center"
        }
    }

    /// The part of the screen this layout covers, as fractions with the origin at the TOP left (how the picker
    /// draws it). `center` is shown as a smaller centered box.
    public var unit: CGRect {
        switch self {
        case .leftHalf: return CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf: return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .leftThird: return CGRect(x: 0, y: 0, width: 1.0 / 3, height: 1)
        case .centerThird: return CGRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1)
        case .rightThird: return CGRect(x: 2.0 / 3, y: 0, width: 1.0 / 3, height: 1)
        case .leftTwoThirds: return CGRect(x: 0, y: 0, width: 2.0 / 3, height: 1)
        case .rightTwoThirds: return CGRect(x: 1.0 / 3, y: 0, width: 2.0 / 3, height: 1)
        case .topLeft: return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight: return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft: return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight: return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .topHalf: return CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf: return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .maximize: return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .center: return CGRect(x: 0.2, y: 0.15, width: 0.6, height: 0.7)
        }
    }

    /// The picker, grouped by kind. Within a group, choices sit where they'd land on the screen.
    public static let groups: [SnapGroup] = [
        SnapGroup(title: "Halves", columns: 2, rows: [[.leftHalf, .rightHalf], [.topHalf, .bottomHalf]]),
        SnapGroup(title: "Quarters", columns: 2, rows: [[.topLeft, .topRight], [.bottomLeft, .bottomRight]]),
        SnapGroup(title: "Thirds", columns: 3, rows: [[.leftThird, .centerThird, .rightThird], [.leftTwoThirds, .rightTwoThirds]]),
        SnapGroup(title: "Fill", columns: 1, rows: [[.maximize], [.center]]),
    ]

    /// The window's new frame on a screen whose usable area (no menu bar, no Dock) is `visible`.
    /// `current` is the window's present size, which `center` keeps when it fits.
    public func frame(in visible: CGRect, current: CGSize) -> CGRect {
        let v = visible.integral
        if self == .center {
            let w = min(current.width, v.width), h = min(current.height, v.height)
            return CGRect(x: (v.midX - w / 2).rounded(), y: (v.midY - h / 2).rounded(), width: w, height: h)
        }
        let u = unit
        // Whole points, with neighbouring layouts sharing an edge exactly.
        let x0 = (v.minX + u.minX * v.width).rounded(), x1 = (v.minX + u.maxX * v.width).rounded()
        let top0 = (v.maxY - u.minY * v.height).rounded(), top1 = (v.maxY - u.maxY * v.height).rounded()
        return CGRect(x: x0, y: top1, width: x1 - x0, height: top0 - top1)
    }
}

public struct SnapGroup: Sendable, Equatable {
    public let title: String
    /// How many tile widths the group is; a row with fewer choices stretches them across.
    public let columns: Int
    public let rows: [[SnapLayout]]
}

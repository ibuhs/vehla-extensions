import CoreGraphics

/// Space other apps' docks take at a display's edges, in points in from each edge.
public struct EdgeInsets: Sendable, Equatable {
    public var bottom: CGFloat
    public var left: CGFloat
    public var right: CGFloat
    public init(bottom: CGFloat = 0, left: CGFloat = 0, right: CGFloat = 0) {
        self.bottom = bottom; self.left = left; self.right = right
    }
    public static let none = EdgeInsets()
}

/// Finding how far a dock reaches in from a display's edge, and the area it leaves for windows.
///
/// macOS's `visibleFrame` only leaves room for Apple's own Dock. Docks from other apps (Vehla's Doki Dock,
/// DockDoor and the like) are floating windows, often as big as the whole screen with the dock drawn inside, so
/// their size says nothing. What does is where they catch the pointer: the dock does, the rest lets clicks through.
public enum DockScan {
    /// Places along the edge that are tried, as fractions of its length. A dock is usually centred and at least a
    /// fifth of the edge long, so at least one of these lands on it.
    public static let samples: [CGFloat] = [0.125, 0.25, 0.375, 0.5, 0.625, 0.75, 0.875]
    public static let step: CGFloat = 6
    /// Narrower than this is a hot zone for showing a hidden dock, not a dock.
    public static let minimumDock: CGFloat = 20

    public enum Edge: Sendable, Equatable { case bottom, left, right }

    /// What kind of dock a floating window could be, judged by its own shape and place rather than by the screen's
    /// size, so a short dock on a wide display counts as much as a long one on a laptop.
    public enum Kind: Sendable, Equatable {
        case none
        /// About the size of a dock, against an edge and roughly centred along it: measured by what it holds.
        case dockSized([Edge])
        /// Much bigger, with a dock drawn somewhere inside: measured by where it catches the pointer.
        case screenSized([Edge])
    }

    /// Long enough along the edge to be a dock (two or three icons), and thick enough not to be a hot zone.
    public static let minimumLength: CGFloat = 80

    public static func classify(_ window: CGRect, on screen: CGRect) -> Kind {
        let part = window.intersection(screen)
        guard !part.isNull, part.width > 0, part.height > 0 else { return .none }
        let nearBottom = part.maxY >= screen.maxY - 30
        let nearLeft = part.minX <= screen.minX + 30
        let nearRight = part.maxX >= screen.maxX - 30

        if part.height > screen.height * 0.3, part.width > screen.width * 0.25 {
            var edges: [Edge] = []
            if nearBottom, part.width >= screen.width * 0.5 { edges.append(.bottom) }
            if nearLeft, part.height >= screen.height * 0.5 { edges.append(.left) }
            if nearRight, part.height >= screen.height * 0.5 { edges.append(.right) }
            return edges.isEmpty ? .none : .screenSized(edges)
        }

        // A widget tucked in a corner (a mini player, say) isn't centred, so it isn't taken for a dock.
        var edges: [Edge] = []
        if nearBottom, part.width >= minimumLength, part.height >= minimumDock, part.height <= screen.height * 0.3,
           abs(part.midX - screen.midX) <= screen.width * 0.25 || part.width >= screen.width * 0.5 {
            edges.append(.bottom)
        }
        for (near, edge) in [(nearLeft, Edge.left), (nearRight, Edge.right)] where near {
            if part.height >= minimumLength, part.width >= minimumDock, part.width <= screen.width * 0.25,
               abs(part.midY - screen.midY) <= screen.height * 0.25 || part.height >= screen.height * 0.5 {
                edges.append(edge)
            }
        }
        return edges.isEmpty ? .none : .dockSized(edges)
    }

    /// How far a dock reaches in from one edge. `isDock(along, depth)` says whether the point `along` the edge
    /// (0 to 1) and `depth` points in from it belongs to the dock. A floating dock may leave a gap at the edge, so
    /// the first 40 points are searched even before the dock is found; above it, the first miss ends the search.
    public static func reach(limit: CGFloat, isDock: (CGFloat, CGFloat) -> Bool) -> CGFloat {
        var best: CGFloat = 0
        for along in samples {
            var depth: CGFloat = 2, found: CGFloat = 0
            while depth <= limit {
                if isDock(along, depth) { found = depth }
                else if found > 0 || depth > 40 { break }
                depth += step
            }
            // Then point by point above the last hit, to the dock's exact edge.
            if found > 0 {
                var exact = found + 1
                while exact < found + step, exact <= limit, isDock(along, exact) { found = exact; exact += 1 }
            }
            best = max(best, found)
        }
        guard best >= minimumDock else { return 0 }
        // Exactly to the dock's edge, as macOS does with its own Dock: some dock apps (DockDoor) stretch a window
        // that stops short of them down to their edge, and a gap here would have the two of them disagreeing.
        return best.rounded(.up)
    }

    /// The space a dock takes in from each edge it sits against, given what it draws (`content`, top-left
    /// coordinates). Only edges the dock is near count. Windows go right up to it, as they do to macOS's Dock.
    public static func insets(for content: CGRect, on screen: CGRect) -> EdgeInsets {
        var insets = EdgeInsets()
        guard !content.isNull, content.width > 0, content.height > 0 else { return insets }
        let gap: CGFloat = 0
        if content.maxY >= screen.maxY - 40, content.height <= screen.height * 0.3, content.width >= content.height {
            insets.bottom = (screen.maxY - content.minY + gap).rounded(.up)
        }
        if content.minX <= screen.minX + 40, content.width <= screen.width * 0.25, content.height > content.width {
            insets.left = (content.maxX - screen.minX + gap).rounded(.up)
        }
        if content.maxX >= screen.maxX - 40, content.width <= screen.width * 0.25, content.height > content.width {
            insets.right = (screen.maxX - content.minX + gap).rounded(.up)
        }
        return insets
    }

    /// The larger of two measurements on each edge.
    public static func combine(_ a: EdgeInsets, _ b: EdgeInsets) -> EdgeInsets {
        EdgeInsets(bottom: max(a.bottom, b.bottom), left: max(a.left, b.left), right: max(a.right, b.right))
    }

    /// `visible` with the docks' space taken off, in top-left coordinates (the window server's and
    /// Accessibility's), where `screen` is the display's whole frame. Insets that would leave too little are ignored.
    public static func usable(_ visible: CGRect, screen: CGRect, insets: EdgeInsets) -> CGRect {
        let minX = max(visible.minX, screen.minX + insets.left)
        let maxX = min(visible.maxX, screen.maxX - insets.right)
        let maxY = min(visible.maxY, screen.maxY - insets.bottom)
        guard maxX - minX >= visible.width * 0.5, maxY - visible.minY >= visible.height * 0.5 else { return visible }
        return CGRect(x: minX, y: visible.minY, width: maxX - minX, height: maxY - visible.minY)
    }
}

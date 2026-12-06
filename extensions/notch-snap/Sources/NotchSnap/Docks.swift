import AppKit
import ApplicationServices
import NotchSnapCore
import os

/// Measures other apps' docks on a display, so snapped windows sit beside them rather than underneath.
/// Measured when the picker opens, ready by the time the window is dropped.
enum Docks {
    static let queue = DispatchQueue(label: "notch-snap.docks", qos: .userInitiated)
    private struct Measured { let insets: EdgeInsets; let at: Double }
    private static let cache = OSAllocatedUnfairLock<[String: Measured]>(initialState: [:])
    /// A dock can appear, hide or change size at any time, so a measurement is only trusted briefly.
    private static let fresh: Double = 1

    /// Starts measuring a display (top-left coordinates). Called when the picker opens.
    static func refresh(_ screen: CGRect) {
        queue.async { store(measure(screen), for: screen) }
    }

    /// The docks on a display: the latest measurement if it's recent, otherwise measured now, waiting at most
    /// `wait` seconds (an app that has stopped answering can't hold up the snap; it just goes without).
    static func insets(for screen: CGRect, wait: Double = 0.5) -> EdgeInsets {
        // Queued behind any measurement already under way (from when the picker opened), so its result is used;
        // measured again if that's more than a moment old.
        let done = DispatchSemaphore(value: 0)
        queue.async {
            let known = cache.withLock { $0["\(screen)"] }
            if known.map({ CACurrentMediaTime() - $0.at >= fresh }) ?? true { store(measure(screen), for: screen) }
            done.signal()
        }
        guard done.wait(timeout: .now() + wait) == .success else { return .none }
        return cache.withLock { $0["\(screen)"]?.insets } ?? .none
    }

    private static func store(_ insets: EdgeInsets, for screen: CGRect) {
        cache.withLock { $0["\(screen)"] = Measured(insets: insets, at: CACurrentMediaTime()) }
    }

    /// Finds other apps' floating windows along the bottom and sides, and how much of the edge each dock takes.
    /// A window about the size of a dock is measured by what it holds (Vehla's Doki Dock, for one, is a 106 pt
    /// window around a 52 pt bar). A window as big as the screen with a dock drawn inside (DockDoor, for one) is
    /// measured by where it catches the pointer.
    static func measure(_ screen: CGRect) -> EdgeInsets {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return .none }
        let top = Int(CGWindowLevelForKey(.screenSaverWindow))
        var insets = EdgeInsets()
        var bottom = Set<pid_t>(), left = Set<pid_t>(), right = Set<pid_t>()
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer > 0, layer < top,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  let owner = info[kCGWindowOwnerPID as String] as? Int else { continue }
            let pid = pid_t(owner)
            // Apple's own Dock is already left out of the usable area; its other floating windows aren't docks.
            if pid != getpid(), NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("com.apple.") ?? true {
                continue
            }
            switch DockScan.classify(bounds, on: screen) {
            case .none: continue
            case .dockSized:
                switch contents(pid: pid, window: bounds, screen: screen) {
                case .shown(let content): insets = DockScan.combine(insets, DockScan.insets(for: content, on: screen))
                case .hidden: break   // the window stays, but its dock has slid off the screen
                case .unknown: insets = DockScan.combine(insets, DockScan.insets(for: bounds.intersection(screen), on: screen))
                }
            case .screenSized(let edges):
                if edges.contains(.bottom) { bottom.insert(pid) }
                if edges.contains(.left) { left.insert(pid) }
                if edges.contains(.right) { right.insert(pid) }
            }
        }
        guard !(bottom.isEmpty && left.isEmpty && right.isEmpty) else { return insets }

        let system = AXUIElementCreateSystemWide()
        func owner(at point: CGPoint) -> pid_t? {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit else { return nil }
            var pid: pid_t = 0
            return AXUIElementGetPid(hit, &pid) == .success ? pid : nil
        }
        var caught = EdgeInsets()
        if !bottom.isEmpty {
            caught.bottom = DockScan.reach(limit: screen.height * 0.3) { along, depth in
                owner(at: CGPoint(x: screen.minX + along * screen.width, y: screen.maxY - depth)).map(bottom.contains) ?? false
            }
        }
        if !left.isEmpty {
            caught.left = DockScan.reach(limit: screen.width * 0.25) { along, depth in
                owner(at: CGPoint(x: screen.minX + depth, y: screen.minY + along * screen.height)).map(left.contains) ?? false
            }
        }
        if !right.isEmpty {
            caught.right = DockScan.reach(limit: screen.width * 0.25) { along, depth in
                owner(at: CGPoint(x: screen.maxX - depth, y: screen.minY + along * screen.height)).map(right.contains) ?? false
            }
        }
        return DockScan.combine(insets, caught)
    }

    private enum Contents { case shown(CGRect), hidden, unknown }

    /// The part of the screen a window's contents take up, from the app's Accessibility description: everything in
    /// it that's smaller than the window itself. A dock that hides often keeps its window and slides the bar off
    /// the screen, so contents that are all off screen mean hidden. Unknown if the app doesn't describe them.
    private static func contents(pid: pid_t, window bounds: CGRect, screen: CGRect) -> Contents {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement],
              let window = windows.first(where: { element in
                  AXUIElementSetMessagingTimeout(element, 0.3)
                  return Windows.frame(of: element).map { SnapFit.close($0, bounds, within: 2) } ?? false
              }) else { return .unknown }
        var content = CGRect.null
        var described = false
        var level: [AXUIElement] = [window]
        var visited = 0
        for _ in 0..<5 {
            var next: [AXUIElement] = []
            for element in level {
                var children: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
                      let children = children as? [AXUIElement] else { continue }
                for child in children {
                    visited += 1
                    guard visited <= 150 else { break }
                    AXUIElementSetMessagingTimeout(child, 0.3)
                    if let frame = Windows.frame(of: child), frame.width > 0, frame.height > 0,
                       frame.height < bounds.height * 0.9 || frame.width < bounds.width * 0.9 {
                        described = true
                        let onScreen = frame.intersection(bounds).intersection(screen)
                        if !onScreen.isNull, onScreen.width > 1, onScreen.height > 1 { content = content.union(onScreen) }
                    } else {
                        next.append(child)   // as big as the window: look inside
                    }
                }
            }
            level = next
            if level.isEmpty || visited > 150 { break }
        }
        guard described else { return .unknown }
        return content.isNull ? .hidden : .shown(content)
    }
}

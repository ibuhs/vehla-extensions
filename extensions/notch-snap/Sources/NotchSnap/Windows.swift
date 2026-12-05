import AppKit
import ApplicationServices
import NotchSnapCore
import os

/// A window owned by another app, reached through Accessibility. Only ever used on `Windows.queue`.
struct WindowRef: @unchecked Sendable {
    let element: AXUIElement
    let pid: pid_t
    /// In Accessibility coordinates (origin at the top left of the main screen).
    let frame: CGRect
}

/// What happened when a window was asked to move.
enum SnapResult: Error, Sendable, Equatable {
    case moved
    /// The app keeps the window bigger than the layout (its minimum size); it was placed as close as it goes.
    case tooSmall
    /// The app didn't answer in time.
    case notResponding
    /// The window can't be moved (some panels and system windows), or it closed meanwhile.
    case cantMove
    /// Vehla no longer has Accessibility (turned off, or reset after an update).
    case noAccess
}

/// Finding and moving windows. Every Accessibility call can wait on another app, so all of them run on one
/// background queue and never on Vehla's main thread, each with a short time limit of its own.
enum Windows {
    static let queue = DispatchQueue(label: "notch-snap.windows", qos: .userInteractive)
    /// How long one Accessibility call may wait for an app. Set on each element Notch Snap uses, never process-wide:
    /// setting it on the system-wide element would change it for everything else in Vehla too.
    private static let timeout: Float = 0.25
    /// The newest lookup. Older ones still waiting on the queue are skipped, so clicking around in an app that
    /// has stopped answering can't pile work up behind it.
    private static let latest = OSAllocatedUnfairLock(initialState: 0)

    static var allowed: Bool { AXIsProcessTrusted() }

    /// Asks macOS to show its Accessibility prompt for Vehla.
    static func requestAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func newLookup() -> Int { latest.withLock { $0 += 1; return $0 } }
    static func isLatest(_ id: Int) -> Bool { latest.withLock { $0 == id } }

    // MARK: Finding

    /// The window under a point, if the point is near its top (the strip you drag a window by). `point` is in
    /// Accessibility coordinates. The window server says which window is there without asking the app, so an app
    /// that has stopped answering costs one short wait at most.
    static func titleBarWindow(at point: CGPoint) -> WindowRef? {
        guard let (pid, bounds) = frontWindow(at: point), pid != getpid() else { return nil }
        let fromTop = point.y - bounds.minY
        guard fromTop >= 0, fromTop <= 100, bounds.width > 80, bounds.height > 60 else { return nil }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var hit: AXUIElement?
        var window: AXUIElement?
        if AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, let hit {
            window = Self.window(containing: hit)
        }
        // Some apps don't answer the hit test for their title bar; their window list says which one it is.
        if window == nil { window = matchingWindow(in: app, bounds: bounds) }
        guard let window else { return nil }
        AXUIElementSetMessagingTimeout(window, timeout)
        guard let frame = frame(of: window), !isFullScreen(window) else { return nil }
        return WindowRef(element: window, pid: pid, frame: frame)
    }

    /// The frontmost ordinary window under a point, from the window server (top-left coordinates, like Accessibility).
    private static func frontWindow(at point: CGPoint) -> (pid_t, CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(point),
                  let pid = info[kCGWindowOwnerPID as String] as? Int else { continue }
            return (pid_t(pid), bounds)
        }
        return nil
    }

    private static func matchingWindow(in app: AXUIElement, bounds: CGRect) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { window in
            AXUIElementSetMessagingTimeout(window, timeout)
            return frame(of: window).map { SnapFit.close($0, bounds) } ?? false
        }
    }

    private static func window(containing element: AXUIElement) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, timeout)
        if role(element) == kAXWindowRole as String { return element }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            return (value as! AXUIElement)
        }
        return nil
    }

    private static func role(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
        return value as? String
    }

    private static func isFullScreen(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value)
        return (value as? Bool) == true
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    private static func settable(_ window: AXUIElement, _ attribute: String) -> Bool {
        var result = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(window, attribute as CFString, &result) == .success && result.boolValue
    }

    // MARK: Moving

    /// Moves and resizes a window to a layout inside `visible` (Accessibility coordinates), then watches it for a
    /// moment: macOS's own "drag to the menu bar to fill" and some apps change the frame again just after a drop,
    /// and the layout is put back if that happens. Nothing waits on the queue; the checks are scheduled.
    /// `layout` turns a usable area into the window's frame. The watching stops as soon as the mouse goes down
    /// again (`drag` is no longer the latest), so a window the person grabs straight away is never pulled back.
    static func snap(_ window: WindowRef, visible: CGRect, drag: Int, layout: @escaping @Sendable (CGRect) -> CGRect,
                     done: @escaping @Sendable (SnapResult) -> Void) {
        queue.async {
            guard AXIsProcessTrusted() else { return done(.noAccess) }
            let element = window.element
            guard settable(element, kAXPositionAttribute) else {
                return done(frame(of: element) == nil ? .notResponding : .cantMove)
            }
            let resizable = settable(element, kAXSizeAttribute)
            var area = usable(visible)
            func wanted(in area: CGRect) -> CGRect {
                resizable ? layout(area) : SnapFit.place(window.frame.size, target: layout(area), visible: area)
            }
            var goal = wanted(in: area)
            var result = apply(element, goal, resize: resizable, visible: area)
            // Some displays report their whole height as usable while macOS keeps windows below a menu bar there.
            // When a window is held lower than the top it was given, that strip is learnt and the layout redone.
            if case .success(let placed) = result, abs(goal.minY - area.minY) < 1,
               placed.minY > area.minY + 1, placed.minY - visible.minY < 80 {
                learnTop(placed.minY - visible.minY, for: visible)
                area = usable(visible)
                goal = wanted(in: area)
                result = apply(element, goal, resize: resizable, visible: area)
            }
            switch result {
            case .failure(let failure): done(failure)
            case .success(let placed):
                let target = layout(area)
                watch(UncheckedElement(element), wanted: goal, placed: placed, resize: resizable, visible: area,
                      drag: drag, checks: [0.15, 0.3, 0.5]) { last in
                    let bigger = last.width > target.width + 2 || last.height > target.height + 2
                    done(resizable && bigger ? .tooSmall : .moved)
                }
            }
        }
    }

    /// Hidden strips learnt at the top of displays, by the display's usable area. Only touched on `queue`.
    nonisolated(unsafe) private static var learntTops: [String: CGFloat] = [:]

    private static func usable(_ visible: CGRect) -> CGRect {
        guard let top = learntTops["\(visible)"], top < visible.height / 2 else { return visible }
        return CGRect(x: visible.minX, y: visible.minY + top, width: visible.width, height: visible.height - top)
    }

    private static func learnTop(_ top: CGFloat, for visible: CGRect) { learntTops["\(visible)"] = top.rounded() }

    /// Re-checks the frame after each delay; if something moved the window away from where it was put, puts it back.
    private static func watch(_ ref: UncheckedElement, wanted: CGRect, placed: CGRect, resize: Bool, visible: CGRect,
                              drag: Int, checks: [Double], finished: @escaping @Sendable (CGRect) -> Void) {
        guard let delay = checks.first else { return finished(placed) }
        queue.asyncAfter(deadline: .now() + delay) {
            guard isLatest(drag) else { return finished(placed) }
            // Closed or stopped answering: leave it where it is.
            guard let now = frame(of: ref.element) else { return finished(placed) }
            var placed = placed
            if !SnapFit.close(now, placed, within: 3),
               case .success(let again) = apply(ref.element, wanted, resize: resize, visible: visible) {
                placed = again
            }
            watch(ref, wanted: wanted, placed: placed, resize: resize, visible: visible, drag: drag,
                  checks: Array(checks.dropFirst()), finished: finished)
        }
    }

    /// Size, then position, then size again: an app that won't grow past the screen's edge gets its full size once
    /// it has moved. If the app keeps the window bigger than asked, it's moved back inside the usable area.
    private static func apply(_ window: AXUIElement, _ target: CGRect, resize: Bool, visible: CGRect) -> Result<CGRect, SnapResult> {
        var origin = target.origin, size = target.size
        guard let position = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else {
            return .failure(.cantMove)
        }
        if resize { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent) }
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        if resize { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent) }
        switch moved {
        case .success: break
        case .apiDisabled: return .failure(.noAccess)
        case .cannotComplete: return .failure(.notResponding)
        default: return .failure(.cantMove)
        }
        guard let now = frame(of: window) else { return .failure(.notResponding) }
        guard now.width > target.width + 2 || now.height > target.height + 2 else { return .success(now) }
        // Bigger than the layout: kept against the layout's edges and on the screen.
        var fitted = SnapFit.place(now.size, target: target, visible: visible).origin
        if let fix = AXValueCreate(.cgPoint, &fitted) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, fix)
        }
        return .success(frame(of: window) ?? now)
    }
}

/// AXUIElement is a thread-safe CF type that Swift doesn't know is Sendable.
struct UncheckedElement: @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
}

import AppKit
import ApplicationServices
import NotchSnapCore
import os

/// The window being dragged, as the window server sees it. Found without asking the app anything, so it's known
/// at once even when the app is busy (for example still redrawing after the last snap).
struct Grab: Sendable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    /// In top-left coordinates (the window server's and Accessibility's), when the mouse went down.
    let bounds: CGRect
}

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

/// Finding and moving windows. Spotting the dragged window and checking that it moves only ask the window server,
/// which always answers at once; that is all opening the picker needs. Talking to the app (Accessibility) happens
/// only after the drop, on a background queue, never on Vehla's main thread.
enum Windows {
    /// Window server questions: quick, and never stuck behind an app that is slow to answer.
    static let server = DispatchQueue(label: "notch-snap.server", qos: .userInteractive)
    /// Accessibility: finding the app's window and moving it.
    static let queue = DispatchQueue(label: "notch-snap.windows", qos: .userInitiated)
    /// How long one Accessibility call may wait for an app. Set on each element Notch Snap uses, never process-wide:
    /// setting it on the system-wide element would change it for everything else in Vehla too. An app that has just
    /// been resized can be busy redrawing for a moment, and nothing waits on these calls, so it's not too short.
    private static let timeout: Float = 1
    /// The newest mouse-down. The watching after a snap stops as soon as there's a newer one.
    private static let latest = OSAllocatedUnfairLock(initialState: 0)

    static var allowed: Bool { AXIsProcessTrusted() }

    /// Asks macOS to show its Accessibility prompt for Vehla.
    static func requestAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func newLookup() -> Int { latest.withLock { $0 += 1; return $0 } }
    static func isLatest(_ id: Int) -> Bool { latest.withLock { $0 == id } }

    // MARK: The window server

    /// The window under a point, if the point is near its top (the strip you drag a window by). `point` is in
    /// top-left coordinates. Vehla's own windows are left alone.
    static func grab(at point: CGPoint) -> Grab? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        // Front to back: the first ordinary window under the point is the one the click went to.
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let bounds = bounds(info), bounds.contains(point) else { continue }
            guard let pid = info[kCGWindowOwnerPID as String] as? Int, pid_t(pid) != getpid(),
                  let number = info[kCGWindowNumber as String] as? Int else { return nil }
            let fromTop = point.y - bounds.minY
            guard fromTop >= 0, fromTop <= 100, bounds.width > 80, bounds.height > 60 else { return nil }
            return Grab(id: CGWindowID(number), pid: pid_t(pid), bounds: bounds)
        }
        return nil
    }

    /// Where a window is now, according to the window server.
    static func bounds(of id: CGWindowID) -> CGRect? {
        // The window server wants the IDs themselves in the array, not boxed numbers.
        var values: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: UInt(id))]
        guard let ids = CFArrayCreate(nil, &values, 1, nil),
              let list = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]], let info = list.first else { return nil }
        return bounds(info)
    }

    private static func bounds(_ info: [String: Any]) -> CGRect? {
        guard let dict = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict)
    }

    // MARK: Accessibility

    /// The app's own handle for a grabbed window, matched by where the window server says it is now (after the drop,
    /// when it has stopped moving). Falls back to the app's focused window, which a dragged window almost always is.
    static func resolve(_ grab: Grab) -> WindowRef? {
        let app = AXUIElementCreateApplication(grab.pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        let now = bounds(of: grab.id) ?? grab.bounds
        var window = matchingWindow(in: app, bounds: now)
        if window == nil {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                let focused = value as! AXUIElement
                AXUIElementSetMessagingTimeout(focused, timeout)
                // Same size is enough: an app can be a moment late reporting where it was dropped.
                if let frame = frame(of: focused), abs(frame.width - now.width) <= 4, abs(frame.height - now.height) <= 4 {
                    window = focused
                }
            }
        }
        guard let window, let frame = frame(of: window), !isFullScreen(window) else { return nil }
        return WindowRef(element: window, pid: grab.pid, frame: frame)
    }

    private static func matchingWindow(in app: AXUIElement, bounds: CGRect) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        return windows.first { window in
            AXUIElementSetMessagingTimeout(window, timeout)
            return frame(of: window).map { SnapFit.close($0, bounds, within: 3) } ?? false
        }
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
    /// `layout` turns a usable area into the window's frame. Other apps' docks on the display (`screen`, its whole
    /// frame) are kept clear. The watching stops as soon as the mouse goes down again (`drag` is no longer the
    /// latest), so a window the person grabs straight away is never pulled back.
    static func snap(_ grab: Grab, screen: CGRect, visible: CGRect, drag: Int, layout: @escaping @Sendable (CGRect) -> CGRect,
                     done: @escaping @Sendable (SnapResult) -> Void) {
        queue.async {
            guard AXIsProcessTrusted() else { return done(.noAccess) }
            guard let window = resolve(grab) else {
                // Gone, or the app didn't say which window it was.
                return done(bounds(of: grab.id) == nil ? .cantMove : .notResponding)
            }
            let element = window.element
            guard settable(element, kAXPositionAttribute) else {
                return done(frame(of: element) == nil ? .notResponding : .cantMove)
            }
            let resizable = settable(element, kAXSizeAttribute)
            let docks = Docks.insets(for: screen)
            func usable() -> CGRect { DockScan.usable(self.usable(visible), screen: screen, insets: docks) }
            var area = usable()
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
                area = usable()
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

    /// Re-checks the frame after each delay. If something made the window bigger again (macOS's own fill, or an app
    /// restoring its size), the layout is put back. A window moved or made smaller is left alone: that's another
    /// app keeping windows clear of something, like a dock that moves windows off itself, and putting it back
    /// would only start a tug of war.
    private static func watch(_ ref: UncheckedElement, wanted: CGRect, placed: CGRect, resize: Bool, visible: CGRect,
                              drag: Int, checks: [Double], finished: @escaping @Sendable (CGRect) -> Void) {
        guard let delay = checks.first else { return finished(placed) }
        queue.asyncAfter(deadline: .now() + delay) {
            guard isLatest(drag) else { return finished(placed) }
            // Closed or stopped answering: leave it where it is.
            guard let now = frame(of: ref.element) else { return finished(placed) }
            var placed = placed
            let grew = now.width > placed.width + 3 || now.height > placed.height + 3
            if grew, case .success(let again) = apply(ref.element, wanted, resize: resize, visible: visible) {
                placed = again
            } else if !SnapFit.close(now, placed, within: 3) {
                placed = now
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

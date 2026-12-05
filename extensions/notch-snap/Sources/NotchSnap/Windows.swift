import AppKit
import ApplicationServices
import NotchSnapCore

/// A window owned by another app, reached through Accessibility. Only ever used on `Windows.queue`.
struct WindowRef: @unchecked Sendable {
    let element: AXUIElement
    let pid: pid_t
    /// In Accessibility coordinates (origin at the top left of the main screen).
    let frame: CGRect
}

/// Finding and moving windows. Every Accessibility call can wait on another app, so all of them run on one
/// background queue and never on Vehla's main thread.
enum Windows {
    static let queue = DispatchQueue(label: "notch-snap.windows", qos: .userInteractive)
    // Only touched on `queue`.
    nonisolated(unsafe) private static let systemWide: AXUIElement = {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, 0.25)   // an app that hangs can't hold us up
        return element
    }()

    static var allowed: Bool { AXIsProcessTrusted() }

    /// Asks macOS to show its Accessibility prompt for Vehla.
    static func requestAccess() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// The window under a point, if the point is on its title bar (the strip you drag a window by).
    static func titleBarWindow(at point: CGPoint) -> WindowRef? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success, let hit,
              let window = window(containing: hit) else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        guard pid != getpid(), let frame = frame(of: window), !isFullScreen(window) else { return nil }
        let fromTop = point.y - frame.minY
        guard fromTop >= 0, fromTop <= 60, frame.width > 80, frame.height > 60 else { return nil }
        return WindowRef(element: window, pid: pid, frame: frame)
    }

    private static func window(containing element: AXUIElement) -> AXUIElement? {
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
              let position, let size else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &point)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGRect(origin: point, size: extent)
    }

    /// Moves and resizes. Size, then position, then size again: an app that won't grow past the screen edge
    /// gets its full size once it has moved.
    @discardableResult
    static func set(_ window: AXUIElement, to target: CGRect) -> CGRect? {
        var origin = target.origin, size = target.size
        guard let position = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else { return nil }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
        return frame(of: window)
    }
}

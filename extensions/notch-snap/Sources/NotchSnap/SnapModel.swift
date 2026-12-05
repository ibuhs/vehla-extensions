import AppKit
import NotchSnapCore
import VehlaNotchSDK

/// Watches for a window being dragged under the Notch, shows the picker, and moves the window when it's dropped on
/// a choice. Between drags it does nothing at all.
@MainActor
final class SnapModel {
    private var notch: VehlaNotch?
    private var monitor: Any?
    private let picker = PickerPanel()
    private var tracker = DragTracker()
    private var grabbed: WindowRef?
    private var mouseDown = 0
    private var screen: NSScreen?
    private var geometry: PickerGeometry?
    private var verifying = false
    private var askedForAccess = false
    private var screenObserver: NSObjectProtocol?

    func start(_ notch: VehlaNotch) {
        self.notch = notch
        // Without Accessibility a window drag can't be told from any other drag, so ask up front, once.
        needsAccessOnce()
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { @Sendable [weak self] event in
            let type = event.type
            onMain { self?.handle(type) }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Rebuilt for the new arrangement, again ahead of time.
                guard let self else { return }
                self.picker.tearDown(); self.geometry = nil
                if let screen = NSScreen.main { self.picker.warmUp(on: screen) }
            }
        }
        if let screen = NSScreen.main { picker.warmUp(on: screen) }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        monitor = nil; screenObserver = nil
        picker.tearDown()
        tracker = DragTracker(); grabbed = nil
        notch?.end("access")
        notch = nil
    }

    // MARK: The drag

    private func handle(_ type: NSEvent.EventType) {
        let point = NSEvent.mouseLocation
        switch type {
        case .leftMouseDown: down(at: point)
        case .leftMouseDragged: dragged(to: point)
        case .leftMouseUp: up(at: point)
        default: break
        }
    }

    private func down(at point: CGPoint) {
        tracker.down(at: point)
        grabbed = nil
        mouseDown += 1
        guard Windows.allowed, let main = NSScreen.screens.first?.frame.height else { return }
        let id = mouseDown
        let axPoint = Flip.pointToAX(point, mainHeight: main)
        // Looked up in the background: some apps answer slowly, and the drag mustn't wait for them.
        Windows.queue.async { [weak self] in
            guard self != nil else { return }
            let window = Windows.titleBarWindow(at: axPoint)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.mouseDown == id, let window else { return }
                    self.grabbed = window
                    self.tracker.grabbedWindow()
                }
            }
        }
    }

    private func dragged(to point: CGPoint) {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) else { return }
        if screen != self.screen || geometry == nil {
            self.screen = screen
            geometry = PickerGeometry(notchHeight: PickerPanel.notchHeight(of: screen))
            if picker.isShown { picker.hide(animated: false); tracker = reopened(tracker) }
        }
        guard let geometry else { return }
        let panel = picker.isShown ? picker.frame : geometry.frame(on: screen.frame)
        switch tracker.moved(to: point, trigger: geometry.trigger(on: screen.frame), keepOpen: geometry.keepOpen(panel)) {
        case .open: openIfMoved(on: screen, geometry: geometry)
        case .close: picker.hide()
        case .none: break
        }
        if picker.isShown { picker.hover(geometry.layout(at: point, panel: picker.frame)) }
    }

    private func reopened(_ tracker: DragTracker) -> DragTracker {
        var copy = tracker
        _ = copy.up()
        return copy
    }

    /// Only for a window that really moved: dragging the title bar of something that doesn't move (a tab, a
    /// toolbar button) shouldn't open anything.
    private func openIfMoved(on screen: NSScreen, geometry: PickerGeometry) {
        guard let window = grabbed, !verifying else { return }
        verifying = true
        let id = mouseDown
        Windows.queue.async { [weak self] in
            guard self != nil else { return }
            let now = Windows.frame(of: window.element)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.verifying = false
                    guard self.mouseDown == id, self.tracker.isOpen, let screen = self.screen,
                          let now, now.origin != window.frame.origin else { return }
                    self.picker.state.allowed = Windows.allowed
                    self.picker.show(on: screen, geometry: geometry)
                    self.picker.hover(geometry.layout(at: NSEvent.mouseLocation, panel: self.picker.frame))
                }
            }
        }
    }

    private func up(at point: CGPoint) {
        let chosen = picker.isShown ? picker.state.hovered : nil
        _ = tracker.up()
        picker.hide()
        guard let chosen, let window = grabbed, let screen = self.screen else { grabbed = nil; return }
        grabbed = nil
        snap(window, to: chosen, on: screen)
    }

    // MARK: Moving the window

    private func snap(_ window: WindowRef, to layout: SnapLayout, on screen: NSScreen) {
        guard let main = NSScreen.screens.first?.frame.height else { return }
        let visible = screen.visibleFrame
        let size = window.frame.size
        let target = Flip.toAX(layout.frame(in: visible, current: size), mainHeight: main)
        // A moment's wait lets macOS finish dropping the window (and its own edge tiling) first, then the result is
        // checked once, because some apps settle a frame late.
        Windows.queue.asyncAfter(deadline: .now() + 0.08) {
            let first = Windows.set(window.element, to: target)
            if let first, !Self.close(first, target) {
                Thread.sleep(forTimeInterval: 0.2)
                Windows.set(window.element, to: target)
            }
        }
    }

    nonisolated static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    // MARK: Accessibility

    /// Without Accessibility nothing can be moved; say so once per session.
    func needsAccessOnce() {
        guard !askedForAccess, !Windows.allowed else { return }
        askedForAccess = true
        notch?.show(VehlaNotchActivity(
            id: "access", systemImage: "hand.raised.fill", title: "Notch Snap needs Accessibility",
            detail: "Allow Vehla to move windows", duration: 30,
            buttons: [VehlaNotchActivityButton(id: "allow", title: "Allow", systemImage: "gearshape")]))
    }

    func activityAction(_ activityID: String, _ actionID: String) {
        guard activityID == "access" else { return }
        Windows.requestAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        notch?.end("access")
    }
}

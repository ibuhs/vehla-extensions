import AppKit
import NotchSnapCore
import VehlaNotchSDK

/// Watches for a window being dragged under the Notch, shows the picker, and moves the window when it's dropped on
/// a choice. Between drags it does nothing at all.
///
/// Everything here is quick main-thread bookkeeping. Window server questions run on `Windows.server`; anything
/// that talks to another app runs on `Windows.queue`, and only after the drop.
@MainActor
final class SnapModel {
    private var notch: VehlaNotch?
    private var monitor: Any?
    private var screenObserver: NSObjectProtocol?

    /// One picker per Notch height (a MacBook screen and an external display differ), built ahead of time, so
    /// carrying a window onto another display never waits for one to be made.
    private var pickers: [CGFloat: PickerPanel] = [:]
    private var picker: PickerPanel?

    private var tracker = DragTracker()
    private var grabbed: Grab?
    private var drag = 0
    private var screenFrame: CGRect?
    private var geometry: PickerGeometry?
    private var verifying = false
    private var pendingOpen: DispatchWorkItem?
    private var rebuild: DispatchWorkItem?
    private var rebuildAfterDrag = false
    private var watchdog: Timer?
    private var askedForAccess = false

    func start(_ notch: VehlaNotch) {
        self.notch = notch
        guard monitor == nil else { return }
        // Without Accessibility a window drag can't be told from any other drag, so ask up front, once.
        needsAccessOnce()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { @Sendable [weak self] event in
            let type = event.type
            onMain { self?.handle(type) }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { @Sendable [weak self] _ in
            onMain { self?.screensChanged() }
        }
        // Built a moment after Vehla starts rather than during it.
        schedule(&rebuild, after: 1) { $0.warmUp() }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        monitor = nil; screenObserver = nil
        rebuild?.cancel(); pendingOpen?.cancel()
        endDrag()
        pickers.values.forEach { $0.tearDown() }
        pickers = [:]; picker = nil
        notch?.end("access"); notch?.end("notice")
        notch = nil
    }

    // MARK: Screens

    /// Display changes come in bursts (plugging in, waking, changing resolution), so the pickers are rebuilt once
    /// things are quiet, and never in the middle of a drag.
    private func screensChanged() {
        geometry = nil; screenFrame = nil
        if tracker.onTitleBar { rebuildAfterDrag = true; return }
        schedule(&rebuild, after: 0.5) { $0.rebuildPickers() }
    }

    private func rebuildPickers() {
        rebuildAfterDrag = false
        // A different set of displays: anything learnt about their menu bars is learnt again.
        Windows.forgetTopStrips()
        pickers.values.forEach { $0.tearDown() }
        pickers = [:]; picker = nil
        warmUp()
    }

    /// Builds the picker for each kind of screen that's connected now.
    private func warmUp() {
        for screen in NSScreen.screens {
            _ = panel(for: PickerGeometry(notchHeight: PickerPanel.notchHeight(of: screen)), on: screen)
        }
    }

    private func panel(for geometry: PickerGeometry, on screen: NSScreen) -> PickerPanel {
        if let existing = pickers[geometry.notchHeight] { return existing }
        let made = PickerPanel()
        made.warmUp(on: screen, geometry: geometry)
        pickers[geometry.notchHeight] = made
        return made
    }

    private func screen(at point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        return ScreenFinder.index(of: point, in: screens.map(\.frame)).map { screens[$0] }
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
        // A drag whose mouse-up never reached us is finished first.
        if tracker.start != nil { endDrag() }
        tracker.down(at: point)
        let id = Windows.newLookup()
        drag = id
        guard let main = NSScreen.screens.first?.frame.height else { return }
        let axPoint = Flip.pointToAX(point, mainHeight: main)
        // Asked of the window server, off the main thread. It answers in a millisecond or two whatever the app is
        // doing, so the picker is ready long before the window reaches the Notch.
        Windows.server.async { [weak self] in
            guard Windows.isLatest(id) else { return }
            let window = Windows.grab(at: axPoint)
            onMain { [weak self] in
                guard let self, self.drag == id, self.tracker.start != nil, let window else { return }
                self.grabbed = window
                self.tracker.grabbedWindow()
                self.startWatchdog()
                self.primePicker(at: NSEvent.mouseLocation)
            }
        }
    }

    /// Readies the picker for the display the drag is on, invisibly, so it opens without a slow first frame.
    private func primePicker(at point: CGPoint) {
        guard let screen = screen(at: point) else { return }
        let geometry = PickerGeometry(notchHeight: PickerPanel.notchHeight(of: screen))
        panel(for: geometry, on: screen).prime(on: screen, geometry: geometry)
    }

    private func dragged(to point: CGPoint) {
        guard tracker.onTitleBar, let screen = screen(at: point) else { return }
        if screen.frame != screenFrame || geometry == nil {
            // Carried onto another display (or the displays changed): close the picker there; the drag goes on,
            // so it opens again under this display's Notch.
            screenFrame = screen.frame
            let geometry = PickerGeometry(notchHeight: PickerPanel.notchHeight(of: screen))
            self.geometry = geometry
            pendingOpen?.cancel()
            picker?.hide()
            picker?.unprime()
            picker = panel(for: geometry, on: screen)
            picker?.prime(on: screen, geometry: geometry)
            tracker.screenChanged()
        }
        guard let geometry, let picker else { return }
        let panelFrame = picker.isShown ? picker.frame : geometry.frame(on: screen.frame)
        let trigger = geometry.trigger(on: screen.frame)
        switch tracker.moved(to: point, trigger: trigger, keepOpen: geometry.keepOpen(panelFrame)) {
        case .open:
            // With another display right above, the pointer may only be passing through on its way up, so it
            // has to rest under the Notch for a moment first.
            let passing = ScreenFinder.hasScreenAbove(trigger, of: screen.frame, in: NSScreen.screens.map(\.frame))
            let frame = screen.frame
            schedule(&pendingOpen, after: passing ? 0.18 : 0) { model in
                guard model.tracker.isOpen else { return }
                guard !passing || trigger.contains(NSEvent.mouseLocation) else { model.tracker.openFailed(); return }
                model.openIfMoved(on: frame, geometry: geometry)
            }
        case .close:
            pendingOpen?.cancel()
            picker.hide()
        case .none: break
        }
        if picker.isShown { picker.hover(geometry.layout(at: point, panel: picker.frame)) }
    }

    /// Only for a window that really moved: dragging the title bar of something that doesn't move (a tab, a
    /// toolbar button) shouldn't open anything.
    private func openIfMoved(on screenFrame: CGRect, geometry: PickerGeometry) {
        guard let window = grabbed, let picker else { tracker.openFailed(); return }
        guard !verifying else { return }   // the check in flight decides
        verifying = true
        let id = drag, frame = screenFrame
        Windows.server.async { [weak self] in
            let now = Windows.bounds(of: window.id)
            onMain { [weak self] in
                guard let self else { return }
                self.verifying = false
                guard self.drag == id, self.tracker.isOpen, self.picker === picker, self.screenFrame == frame else { return }
                // Not moved (yet): the next movement under the Notch tries again.
                guard let now, now.origin != window.bounds.origin,
                      let screen = NSScreen.screens.first(where: { $0.frame == frame }) else {
                    self.tracker.openFailed(); return
                }
                picker.state.allowed = Windows.allowed
                picker.show(on: screen, geometry: geometry)
                // Measured while the window is carried, so the drop doesn't wait for it.
                if let main = NSScreen.screens.first?.frame.height { Docks.refresh(Flip.toAX(frame, mainHeight: main)) }
                picker.hover(geometry.layout(at: NSEvent.mouseLocation, panel: picker.frame))
            }
        }
    }

    private func up(at point: CGPoint) {
        guard tracker.start != nil else { return }
        var chosen: SnapLayout?
        if let picker, picker.isShown, let geometry {
            // Where the button actually came up; the highlight follows the same test, so it's what was shown.
            chosen = geometry.layout(at: point, panel: picker.frame)
        }
        let window = grabbed
        let screen = screenFrame.flatMap { frame in NSScreen.screens.first { $0.frame == frame } }
        endDrag()
        guard let chosen, let window, let screen else { return }
        snap(window, to: chosen, on: screen)
    }

    private func endDrag() {
        pendingOpen?.cancel()
        picker?.hide()
        pickers.values.forEach { $0.unprime() }
        _ = tracker.up()
        grabbed = nil
        stopWatchdog()
        if rebuildAfterDrag { schedule(&rebuild, after: 0.3) { $0.rebuildPickers() } }
    }

    // MARK: Never stuck

    /// The mouse-up can go somewhere Notch Snap doesn't hear about (Vehla's own windows, Mission Control, a drag
    /// that macOS cancels). While a window is being carried, the button is checked ten times a second, and a drag
    /// whose button is already up is finished as if its mouse-up had arrived.
    private func startWatchdog() {
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { @Sendable [weak self] _ in
            onMain {
                guard let self, NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self.up(at: NSEvent.mouseLocation)
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    // MARK: Moving the window

    private func snap(_ window: Grab, to layout: SnapLayout, on screen: NSScreen) {
        guard let main = NSScreen.screens.first?.frame.height else { return }
        let area = Flip.toAX(screen.visibleFrame, mainHeight: main)
        let whole = Flip.toAX(screen.frame, mainHeight: main)
        let size = window.bounds.size
        let app = NSRunningApplication(processIdentifier: window.pid)?.localizedName ?? "The app"
        Windows.snap(window, screen: whole, visible: area, drag: drag, layout: { usable in
            Flip.toAX(layout.frame(in: Flip.fromAX(usable, mainHeight: main), current: size), mainHeight: main)
        }) { [weak self] result in
            onMain { [weak self] in self?.report(result, app: app, layout: layout) }
        }
    }

    /// Says briefly why a window didn't end up where it was dropped; a normal snap says nothing.
    private func report(_ result: SnapResult, app: String, layout: SnapLayout) {
        switch result {
        case .moved: return
        case .noAccess:
            askedForAccess = false
            needsAccessOnce()
        case .tooSmall:
            notice("\(app) can't be that small", detail: "Placed as close to \(layout.title) as it goes",
                   symbol: "arrow.down.right.and.arrow.up.left")
        case .notResponding:
            notice("\(app) isn't responding", detail: "Try again once it's responding", symbol: "hourglass")
        case .cantMove:
            notice("\(app) won't let this window move", detail: "Some panels and dialogs can't be moved", symbol: "lock.fill")
        }
    }

    private func notice(_ title: String, detail: String, symbol: String) {
        notch?.show(VehlaNotchActivity(id: "notice", systemImage: symbol, title: title, detail: detail, duration: 4))
    }

    // MARK: Accessibility

    /// Without Accessibility nothing can be moved; say so once (and again if it's lost later). Checked off the
    /// main thread.
    func needsAccessOnce() {
        guard !askedForAccess else { return }
        Windows.queue.async { [weak self] in
            guard !AXIsProcessTrusted() else { return }
            onMain { [weak self] in
                guard let self, !self.askedForAccess else { return }
                self.askedForAccess = true
                self.notch?.show(VehlaNotchActivity(
                    id: "access", systemImage: "hand.raised.fill", title: "Notch Snap needs Accessibility",
                    detail: "Allow Vehla to move windows", duration: 30,
                    buttons: [VehlaNotchActivityButton(id: "allow", title: "Allow", systemImage: "gearshape")]))
            }
        }
    }

    func activityAction(_ activityID: String, _ actionID: String) {
        guard activityID == "access" else { return }
        Windows.requestAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        notch?.end("access")
    }

    // MARK: Helpers

    /// Runs `work` after `delay` on the main thread, replacing anything already waiting in `slot`.
    private func schedule(_ slot: inout DispatchWorkItem?, after delay: Double, _ work: @escaping @MainActor (SnapModel) -> Void) {
        slot?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if let self { work(self) } }
        }
        slot = item
        if delay <= 0 { DispatchQueue.main.async(execute: item) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item) }
    }
}

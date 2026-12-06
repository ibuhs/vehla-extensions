import AppKit
import NotchSnapCore
import SwiftUI

@MainActor
final class PickerState: ObservableObject {
    @Published var hovered: SnapLayout?
    @Published var allowed = true
}

/// The choices, grouped by kind on a glass panel. Drawn once when the panel is made; afterwards only the
/// highlighted tile changes.
struct PickerView: View {
    @ObservedObject var state: PickerState
    let geometry: PickerGeometry

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Measured from Vehla's own open Notch: solid black for the top half, then clearing steadily until the
            // blurred wallpaper shows through at the bottom edge.
            LinearGradient(stops: Self.fade, startPoint: .top, endPoint: .bottom)
            ForEach(geometry.groups, id: \.group.title) { item in
                GroupLabel(title: item.group.title)
                    .frame(width: item.rect.width, height: PickerGeometry.groupTitle)
                    .offset(x: item.rect.minX, y: item.rect.minY + PickerGeometry.groupPadding - 4)
            }
            ForEach(geometry.tiles, id: \.layout) { tile in
                Tile(layout: tile.layout, lit: state.hovered == tile.layout)
                    .frame(width: tile.rect.width, height: tile.rect.height)
                    .offset(x: tile.rect.minX, y: tile.rect.minY)
            }
            Text(caption)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(state.hovered == nil ? 0.5 : 1))
                .frame(width: geometry.size.width, height: PickerGeometry.labelHeight)
                .offset(y: geometry.size.height - PickerGeometry.bottom - PickerGeometry.grabber - PickerGeometry.labelHeight)
                .contentTransition(.opacity)
            Capsule().fill(.white.opacity(0.6))
                .frame(width: 36, height: 4)
                .offset(x: (geometry.size.width - 36) / 2, y: geometry.size.height - 9)
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        .animation(.easeOut(duration: 0.12), value: state.hovered)
    }

    /// Darkness from top (0) to bottom (1), sampled from a screenshot of Vehla's Notch.
    static let fade: [Gradient.Stop] = [
        (0, 1), (0.55, 1), (0.6, 0.9), (0.65, 0.8), (0.74, 0.6), (0.8, 0.44), (0.84, 0.36),
        (0.88, 0.26), (0.93, 0.16), (0.97, 0.07), (1, 0.03),
    ].map { Gradient.Stop(color: .black.opacity($0.1), location: $0.0) }

    private var caption: String {
        if !state.allowed { return "Allow Accessibility for Vehla to snap windows" }
        return state.hovered?.title ?? "Drop on a layout"
    }
}

/// A quiet section label, as Vehla's Notch views use.
private struct GroupLabel: View {
    let title: String
    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 9, weight: .semibold)).tracking(0.7)
            .foregroundStyle(.white.opacity(0.4))
            .frame(maxWidth: .infinity, alignment: .center)
    }
}

/// A tiny screen with the part the window would fill.
private struct Tile: View {
    let layout: SnapLayout
    let lit: Bool

    var body: some View {
        GeometryReader { proxy in
            let inset: CGFloat = 3
            let w = proxy.size.width - inset * 2, h = proxy.size.height - inset * 2
            let u = layout.unit
            ZStack(alignment: .topLeading) {
                // Flat, like Vehla's own controls on the Notch: a dark key, lit when chosen.
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(lit ? 0.2 : 0.09))
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.white.opacity(lit ? 1 : 0.7))
                    .frame(width: max(3, w * u.width - 1.5), height: max(3, h * u.height - 1.5))
                    .offset(x: inset + w * u.minX + 0.75, y: inset + h * u.minY + 0.75)
            }
        }
        .scaleEffect(lit ? 1.06 : 1)
    }
}

/// The panel that grows out of the Notch. It never takes the mouse: the drag stays with the window, and the
/// highlight follows the pointer from the drag's own events.
///
/// Opening and closing animate a mask in Core Animation, so the motion is run by the system compositor and
/// stays smooth even when Vehla's main thread is busy.
@MainActor
final class PickerPanel {
    let state = PickerState()
    private var panel: NSPanel?
    private var host: NSHostingView<PickerView>?
    private var mask: CAShapeLayer?
    private var geometry: PickerGeometry?
    private var notchWidth: CGFloat = 200
    private(set) var frame: CGRect = .zero
    private(set) var isShown = false
    private var closeGeneration = 0

    /// One frame at 60 Hz: long enough for the window server to have the new frame before the panel is seen.
    private static let reveal: Double = 1.0 / 60

    func show(on screen: NSScreen, geometry: PickerGeometry) {
        closeGeneration += 1
        let generation = closeGeneration
        let panel = prepare(for: screen, geometry: geometry)
        guard let mask, let content = panel.contentView?.layer else { return }
        isShown = true
        // A panel that was off screen (or only primed, invisible) could show the window server's old picture of
        // it for the first frames: unshaped, with a stale view of whatever was behind it. So it stays invisible
        // until its new frame has been drawn, and the opening animation starts then.
        let unseen = !panel.isVisible || panel.alphaValue < 1
        let full = openPath(geometry)
        let start = unseen ? notchPath(geometry) : (mask.presentation()?.path ?? notchPath(geometry))
        let fromOpacity: Float = unseen ? 0 : (content.presentation()?.opacity ?? 0.6)
        mask.removeAllAnimations(); content.removeAllAnimations()
        if !panel.isVisible { panel.alphaValue = 0; panel.orderFrontRegardless() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.path = full
        content.opacity = 1
        CATransaction.commit()

        let begin = CACurrentMediaTime() + (unseen ? Self.reveal : 0)
        let grow = CASpringAnimation(keyPath: "path")
        grow.fromValue = start; grow.toValue = full
        grow.mass = 1; grow.stiffness = 320; grow.damping = 32; grow.initialVelocity = 0
        grow.duration = grow.settlingDuration
        grow.beginTime = begin; grow.fillMode = .backwards
        mask.add(grow, forKey: "grow")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity; fade.toValue = 1; fade.duration = 0.12
        fade.beginTime = begin; fade.fillMode = .backwards
        content.add(fade, forKey: "fade")
        // Sent to the window server now rather than at the end of this turn of the run loop.
        CATransaction.flush()

        guard unseen else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reveal) { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let self, let panel, self.isShown, self.closeGeneration == generation else { return }
                panel.alphaValue = 1
            }
        }
    }

    /// Puts the panel on screen closed and invisible as soon as a window is picked up, so its first frame is drawn
    /// during the drag rather than when it opens (after a long rest that first frame can take a while).
    func prime(on screen: NSScreen, geometry: PickerGeometry) {
        guard !isShown else { return }
        let panel = prepare(for: screen, geometry: geometry)
        guard !panel.isVisible, let mask, let content = panel.contentView?.layer else { return }
        mask.removeAllAnimations(); content.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.path = notchPath(geometry)
        content.opacity = 0
        CATransaction.commit()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        CATransaction.flush()
    }

    /// Takes a primed panel that never opened back off screen.
    func unprime() {
        guard !isShown, let panel, panel.isVisible, panel.alphaValue == 0 else { return }
        panel.orderOut(nil)
    }

    func hide(animated: Bool = true) {
        guard isShown, let panel, let mask, let geometry, let content = panel.contentView?.layer else { return }
        isShown = false
        state.hovered = nil
        closeGeneration += 1
        let generation = closeGeneration
        guard animated else { panel.alphaValue = 0; panel.orderOut(nil); return }
        let end = notchPath(geometry)
        let from = mask.presentation()?.path ?? mask.path
        mask.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.path = end
        content.opacity = 0
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setCompletionBlock { @Sendable [weak self] in
            onMain {
                // Not if it was opened again meanwhile.
                guard let self, self.closeGeneration == generation else { return }
                // Invisible before it goes, so the picture the window server keeps of it is a blank one.
                self.panel?.alphaValue = 0
                self.panel?.orderOut(nil)
            }
        }
        let shrink = CABasicAnimation(keyPath: "path")
        shrink.fromValue = from; shrink.toValue = end
        shrink.duration = 0.18; shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
        mask.add(shrink, forKey: "shrink")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0; fade.duration = 0.18; fade.beginTime = CACurrentMediaTime() + 0.04
        fade.fillMode = .backwards
        content.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    /// Builds and draws the panel ahead of time, off screen, so the first drag doesn't wait for it.
    func warmUp(on screen: NSScreen, geometry: PickerGeometry) {
        guard panel == nil else { return }
        let panel = prepare(for: screen, geometry: geometry)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.orderOut(nil)
    }

    func hover(_ layout: SnapLayout?) { if state.hovered != layout { state.hovered = layout } }

    func tearDown() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil; host = nil; mask = nil; isShown = false
    }

    // MARK: Building

    /// Made once per screen layout and kept, so opening never waits on building views.
    private func prepare(for screen: NSScreen, geometry: PickerGeometry) -> NSPanel {
        notchWidth = Self.notchWidth(of: screen)
        let target = geometry.frame(on: screen.frame)
        if let panel, self.geometry == geometry {
            if panel.frame != target { panel.setFrame(target, display: false) }
            frame = target
            return panel
        }
        tearDown()
        self.geometry = geometry
        let panel = NSPanel(contentRect: target, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let host = NSHostingView(rootView: PickerView(state: state, geometry: geometry))
        let root = NSView(frame: CGRect(origin: .zero, size: geometry.size))
        root.wantsLayer = true
        root.addSubview(Self.glass(size: geometry.size))
        host.frame = root.bounds
        host.autoresizingMask = [.width, .height]
        root.addSubview(host)
        let mask = CAShapeLayer()
        mask.frame = root.bounds
        mask.path = notchPath(geometry)
        root.layer?.mask = mask
        panel.contentView = root
        panel.displayIfNeeded()   // draw now, not on first show
        self.panel = panel; self.host = host; self.mask = mask; frame = target
        return panel
    }

    /// The same material as Vehla's Notch: clear Liquid Glass, which shows what's behind it sharply and bends it
    /// at the rounded edge, with a bright rim. The glass has the panel's own rounded shape (its top runs past the
    /// panel and is hidden under the black), so the edge effects appear where they should. Before macOS 26, a
    /// light frosted blur.
    private static func glass(size: CGSize) -> NSView {
        let s = PickerGeometry.shoulder
        let frame = CGRect(x: s, y: 0, width: size.width - s * 2, height: size.height + PickerPanel.bottomRadius)
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.style = .clear
            glass.cornerRadius = PickerPanel.bottomRadius
            glass.tintColor = nil
            ClearGlass.apply(to: glass)
            return glass
        }
        let blur = NSVisualEffectView(frame: frame)
        blur.material = .underWindowBackground
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.wantsLayer = true
        blur.layer?.cornerRadius = PickerPanel.bottomRadius
        blur.layer?.cornerCurve = .continuous
        return blur
    }

    /// The closed shape: the camera housing itself, so the panel looks like it grows out of the Notch.
    private func notchPath(_ geometry: PickerGeometry) -> CGPath {
        let width = min(notchWidth, geometry.size.width - PickerGeometry.shoulder * 2)
        let body = CGRect(x: (geometry.size.width - width) / 2, y: geometry.size.height - geometry.notchHeight,
                          width: width, height: geometry.notchHeight)
        return Self.shape(body: body, shoulder: 5, radius: min(10, geometry.notchHeight / 3))
    }

    private func openPath(_ geometry: PickerGeometry) -> CGPath {
        let s = PickerGeometry.shoulder
        return Self.shape(body: CGRect(x: s, y: 0, width: geometry.size.width - s * 2, height: geometry.size.height),
                          shoulder: s, radius: PickerPanel.bottomRadius)
    }

    /// Like Vehla's open Notch: the top flares out into the screen's edge, the bottom is rounded. Always drawn with
    /// the same steps, so the closed shape can morph into the open one.
    static func shape(body b: CGRect, shoulder s: CGFloat, radius r: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: b.minX - s, y: b.maxY))
        p.addLine(to: CGPoint(x: b.maxX + s, y: b.maxY))
        p.addQuadCurve(to: CGPoint(x: b.maxX, y: b.maxY - s), control: CGPoint(x: b.maxX, y: b.maxY))
        p.addLine(to: CGPoint(x: b.maxX, y: b.minY + r))
        p.addQuadCurve(to: CGPoint(x: b.maxX - r, y: b.minY), control: CGPoint(x: b.maxX, y: b.minY))
        p.addLine(to: CGPoint(x: b.minX + r, y: b.minY))
        p.addQuadCurve(to: CGPoint(x: b.minX, y: b.minY + r), control: CGPoint(x: b.minX, y: b.minY))
        p.addLine(to: CGPoint(x: b.minX, y: b.maxY - s))
        p.addQuadCurve(to: CGPoint(x: b.minX - s, y: b.maxY), control: CGPoint(x: b.minX, y: b.maxY))
        p.closeSubpath()
        return p
    }

    nonisolated static let bottomRadius: CGFloat = 35

    static func notchWidth(of screen: NSScreen) -> CGFloat {
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            return max(120, screen.frame.width - left.width - right.width)
        }
        return 190
    }

    static func notchHeight(of screen: NSScreen) -> CGFloat {
        max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY, 24)
    }
}


/// The clear, refracting glass Vehla's Notch uses ("Apple's translucent Liquid Glass"): sharp, bending what's behind
/// it at the edges, with a bright rim. AppKit's public styles only offer frosted glass, so this sets the same
/// undocumented variant Vehla does. Every setting is checked first, so a macOS update that changes them leaves
/// ordinary clear glass, never a crash.
@available(macOS 26, *)
enum ClearGlass {
    static let variant = 11

    static func apply(to glass: NSGlassEffectView) {
        set(glass, "set_variant:", variant)
        set(glass, "set_contentLensing:", true)
    }

    private static func set(_ glass: NSGlassEffectView, _ selector: String, _ value: Any) {
        guard glass.responds(to: NSSelectorFromString(selector)) else { return }
        let key = String(selector.dropFirst(3).dropLast())   // "set_variant:" -> "_variant"
        glass.setValue(value, forKey: key)
    }
}

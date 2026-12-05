# Notch Snap

Drag a window by its title bar up under the Notch. A panel matched to Vehla's open Notch (solid black for the top
half, then the same clear, refracting Liquid Glass Vehla uses: sharp, bending what's behind it at the edges, with a
bright rim; flared top corners, 35 pt bottom corners, the handle bar) grows out of the Notch with 15 layouts in groups: **Halves** (left, right, top,
bottom), **Quarters** (in screen order), **Thirds** (and two thirds beneath) and **Fill** (full screen, centred). Let go over one and the window moves there; let
go anywhere else and nothing happens. There is no tab: nothing appears until you drag a window up.

## Smoothness
- The panel is built and drawn when Vehla starts, so opening it never waits on building views.
- Opening and closing animate a mask in Core Animation (a spring out of the Notch's own shape, a quick ease
  back in), which the system compositor runs: a busy main thread can't make it stutter.
- Each mouse movement costs about half a microsecond on the main thread; finding the grabbed window and moving
  it happen on a background queue, so a slow app can't hold up Vehla.
- Between drags it does nothing: no timers, only a mouse-button monitor.

## Glass
AppKit's public glass styles are all frosted. The clear, refracting look Vehla's Notch has comes from an
undocumented glass variant (`_variant` 11 with `_contentLensing`), which Notch Snap sets the same way. Each setting
is checked before use, so if a macOS update changes them the panel falls back to ordinary glass rather than failing.
Before macOS 26 it uses a frosted blur.

## Needs
**Accessibility** for Vehla (moving another app's windows). Notch Snap asks once when it starts.

## Notes
- Only a window that actually moves opens the panel, so dragging a tab or a toolbar button doesn't.
- Full-screen windows and Vehla's own windows are left alone; some apps refuse certain sizes.
- macOS's own **Drag windows to screen edges to tile** may also react near the top edge. Notch Snap applies its
  layout just after macOS and checks it once, so it wins; turn the macOS option off (System Settings > Desktop &
  Dock) if you see both.
- Holding a dragged window against the very top edge can open Mission Control.
- After reinstalling, quit and reopen Vehla: it keeps running the old code until then.

## Develop
`swift test` covers the layouts, coordinate flipping, the picker's hit areas and the drag logic.
`./build.sh` builds `dist/Notch Snap`.

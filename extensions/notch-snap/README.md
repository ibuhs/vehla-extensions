# Notch Snap

Drag a window by its title bar up under the Notch. A panel matched to Vehla's open Notch (solid black for the top
half, then the same clear, refracting Liquid Glass Vehla uses: sharp, bending what's behind it at the edges, with a
bright rim; flared top corners, 35 pt bottom corners, the handle bar) grows out of the Notch with 15 layouts in groups: **Halves** (left, right, top,
bottom), **Quarters** (in screen order), **Thirds** (and two thirds beneath) and **Fill** (full screen, centred). Let go over one and the window moves there; let
go anywhere else and nothing happens. There is no tab: nothing appears until you drag a window up.

## Several displays
- Works on every display, the MacBook's own and external ones: the panel hangs from the top of whichever display
  the pointer is on, sized to that display's Notch or menu bar and kept inside its edges.
- Carry a window from one display to another and the panel follows: it closes on the old display and opens
  under the new one's Notch in the same drag, without a new click.
- When another display sits directly above, the pointer passes under the Notch on its way up, so there the panel
  waits for it to rest a moment before opening.
- Other apps' docks are kept clear: Vehla's Doki Dock, DockDoor and the like, at the bottom or either side.
  macOS only leaves room for its own Dock, so Notch Snap measures them while the window is being carried: a
  dock-sized window by what it holds (the Doki Dock's bar, not the taller window around it), and a screen-sized
  window with a dock drawn inside (DockDoor) by where it catches the pointer.
  A hidden dock takes no space, just like macOS's own, including docks that keep their window and slide the bar
  off the screen to hide (the Doki Dock does). Each drop uses a fresh measurement, so hiding or showing the dock
  counts straight away.
- Layouts fill the part of the display windows can use. Some displays report their full height as usable while
  macOS keeps windows below a menu bar there; Notch Snap notices the first time and lays out below it. It only
  learns such a strip from a window the app otherwise moved and sized as asked, never more than a menu bar's
  height, and forgets it whenever displays change, so one misbehaving app can't push every window down.

## Smoothness
- A panel for each kind of display is built a second after Vehla starts, so opening one never waits on building
  views. When displays change, they're rebuilt once things settle, never during a drag.
- Opening and closing animate a mask in Core Animation (a spring out of the Notch's own shape, a quick ease
  back in), which the system compositor runs: a busy main thread can't make it stutter.
- When you pick up a window, the panel is put on screen closed and invisible, so its first frame is drawn during
  the drag. It only becomes visible once a fresh frame is ready, so the first open after a long rest never shows
  an old, unshaped picture of whatever was behind it.
- On the main thread, opening takes about 1 ms and each mouse movement about 4 µs.
- Which window you grabbed, and whether it's moving, comes from the window server, which answers in under a
  millisecond whatever the app is doing. So the panel opens even when the app is busy, for example still
  redrawing after the last snap, and you can grab a window again straight after dropping it.
- The app itself is only asked after the drop, on a background queue, with a time limit on each call, so an app
  that has stopped responding can't hold up Vehla.
- If the window hasn't started moving when the pointer reaches the Notch, the next movement tries again.
- The area that opens the panel is as wide as the panel, so it's easy to hit on a wide display.
- Between drags it does nothing: no timers, only a mouse-button monitor.

## Never stuck
- While a window is carried, the mouse button is checked ten times a second. If the release never reaches Notch
  Snap (it went to Vehla itself, Mission Control, or a drag macOS cancelled), the drag ends and the panel closes.
- After a drop the window is watched for about a second. If macOS's own "drag to the menu bar to fill" or the app
  makes it bigger again, the layout is put back. If another app moves it or makes it smaller (a dock moving
  windows off itself, say), it's left there rather than fought over. Grabbing the window again stops this at once.
- Windows go right up to a dock, measured to the exact point, as they do to macOS's own Dock. Some dock apps
  (DockDoor) stretch a window that stops short of them down to their edge, so leaving a gap had the two
  disagreeing and the window's bottom bobbing up and down.
- Where a window ended up is checked with the window server, not the app. Some apps (Dia, for one) answer with
  an out-of-date frame for a moment, and straight after their own drag ends can ignore a move; a move that didn't
  take is tried again, but only when the app plainly ignored it (the window is still where it was). An app that
  picks its own size, a few points off (rounding, a terminal's rows), is left as it chose, just kept inside the
  usable area. Afterwards, a window made clearly bigger again (macOS's fill, an app restoring its old size) or slid
  back to where it was dropped is put back, twice at most; small changes are never fought over.
- A window the app keeps bigger than the layout is placed against the layout's edges, then asked for the full
  size again, so it still fills the other direction (a wide minimum doesn't cost it height).
- When a window can't go where it was dropped, a short notice says why: the app needs a bigger window (it's
  placed as close as it goes, against the same edges and on screen), the app isn't responding, or the window
  can't be moved. Windows that can't be resized are moved to the layout's edge at their own size.
- If Accessibility is turned off or reset (macOS sometimes does after an update), Notch Snap asks again.

## Glass
AppKit's public glass styles are all frosted. The clear, refracting look Vehla's Notch has comes from an
undocumented glass variant (`_variant` 11 with `_contentLensing`), which Notch Snap sets the same way. Each setting
is checked before use, so if a macOS update changes them the panel falls back to ordinary glass rather than failing.
Before macOS 26 it uses a frosted blur.

## Needs
**Accessibility** for Vehla (moving another app's windows). Notch Snap asks when it starts, and again if access is lost.

## Notes
- Only a window that actually moves opens the panel, so dragging a tab or a toolbar button doesn't.
- Full-screen windows and Vehla's own windows are left alone; some apps refuse certain sizes.
- macOS's own **Drag windows to menu bar to fill screen** reacts at the same place. Notch Snap puts its layout back
  after macOS's, so it wins, but you may see the window flash full size first; turn the macOS option off (System
  Settings > Desktop & Dock > Windows) to avoid that.
- Holding a dragged window against the very top edge can open Mission Control.
- Other window managers that fill the screen when a window is dropped at the top edge (Swish's snap to maximize,
  for one) react only if you let go right at the edge. Let go over a layout in the panel and Notch Snap's wins.
- After reinstalling, quit and reopen Vehla: it keeps running the old code until then.

## Develop
`swift test` covers the layouts, coordinate flipping on displays above, below and beside the main one, the
picker's hit areas and placement, fitting windows with a minimum size, measuring docks, and the drag logic
across displays.
`./build.sh` builds `dist/Notch Snap`.

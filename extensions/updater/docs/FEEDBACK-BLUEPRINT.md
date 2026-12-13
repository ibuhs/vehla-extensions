# Updater: tester feedback blueprint

From the first round of testing (Discord, 6 Dec 2026). The tester has many more apps than we do, which makes
their findings valuable. Each item says what was asked, what Updater does today, why, and what to build.
Updater 1.3.0 is the baseline.

**Status:** items 1 to 6 are built in Updater 1.4.0. Still to do: "Open apps to update" and "Open App Store
Updates" (item 2, second step), and checking BetterTouchTool, Keychron Assistant and Lexibird with the tester.

## Summary

| # | Asked | Today | Proposal | Priority |
|---|---|---|---|---|
| 1 | DockDoor Pro's update doesn't show | Beta releases are skipped on purpose | Show betas for apps where you opt in, or that are already on a beta | High |
| 2 | Is there an Update All? | Yes, but only shown with 2+ Homebrew/npm updates | Always show it when anything can be updated in one click; say what it covers | High |
| 3 | Ignore an update for a few days or a week; skip a version | Skip and Never exist, hidden in a right-click menu | Add Snooze (1 day, 3 days, 1 week); a visible ⋯ menu on each row | High |
| 4 | Some apps must never be adopted into Homebrew | Every eligible app is offered | Keep apps out of Adopt: built-in list plus your own; hide self-updating apps by default | High |
| 5 | Add an app's appcast and bundle ID by hand | Only feeds in the app's Info.plist are found | "Add a source": appcast URL or GitHub repo, for any app | Medium |
| 6 | "I did just update npm" | The row stays until the next check (up to 6 h) | Quick recheck of Homebrew and npm when the tab opens, if stale | Medium |
| 7 | Don't overload the notch | — | A design rule for everything above | Always |

---

## 1. Beta updates (DockDoor Pro)

**Asked:** DockDoor Pro was ready to update in another updater app (1.9.4 → 1.9.5b1) but not in Updater.

**Today:** DockDoor Pro's feed (`https://pro.dockdoor.net/appcast.xml`) has two releases: 1.9.4 (stable) and
1.9.5b2 marked `<sparkle:channel>beta</sparkle:channel>`. Updater's `Appcast.newest` skips every item with a
channel, so 1.9.4 is the newest it sees and the app counts as up to date. This is deliberate: most people don't
want betas offered. The other app shows betas, probably because the tester turned on DockDoor's beta updates.

**Proposal:**
- **Per app "Include betas"** in the row's ⋯ menu. When on, items in the `beta` channel (and any channel the app
  names) count. Saved by bundle ID.
- **Automatic when you're already on a beta:** if the installed version looks like a pre-release (`b1`, `beta`,
  `rc`, `alpha`), betas are included for that app. Someone on 1.9.5b1 needs to hear about 1.9.5b2 and 1.9.5.
- **Label it:** a small "Beta" tag on the row, so a beta is never mistaken for a release.
- Never offer a beta to someone on a stable release unless they opted in for that app.

**Notes:** Sparkle stores an app's own beta choice in its code, not in a standard setting, so we can't read it.
The opt-in has to live in Updater. Version comparison already handles `1.9.5b2 > 1.9.4`; add tests for
`b`/`beta`/`rc` ordering (`1.9.5b2 < 1.9.5rc1 < 1.9.5`).

## 2. Update All

**Asked:** "Is there an Update All feature, or do we update each app where it says Update?" Another tester saw
the button and confirmed it works. The second tester didn't, with one npm update waiting.

**Today:** The header button **Update N** appears only when **two or more** one-click updates exist
(`model.oneClick.count > 1`). One-click means Homebrew formulae and casks, and npm. App Store, web and
self-updating apps are handed off (App Store, Open app, Download) and are never part of it. Adopt is always
one app at a time.

**Proposal:**
- Show **Update all** from **one** one-click update, labelled with the count: "Update all (1)".
- Hover text says exactly what it covers: "Homebrew and npm: 3. App Store and other apps open on their own."
- **Optional, second step:** a second action, **Open apps to update**, that opens every self-updating app
  (Sparkle and Electron) one after another, so each shows its own updater. Never more than a few at once.
  App Store rows get **Open App Store Updates** (`macappstore://showUpdatesPage`) instead of one tab per app.
- Keep the rule: Updater never downloads or replaces an app by itself.

**Answer for the tester:** Update All covers what Homebrew and npm can install. App Store apps and apps that
update themselves can't be updated from outside the app. Updater sends you to the right place instead.

## 3. Snooze, skip and ignore

**Asked:** "A button to ignore an update temporarily, for some days or a week, and to skip an update."

**Today:** Right-click a row: **Skip <version>** (hidden until a newer version) and **Never update <app>**.
**Show again** in settings brings everything back. There's no snooze, and the right-click menu is easy to miss
(the tester didn't find it).

**Proposal:**
- **Snooze:** 1 day, 3 days, 1 week. Hidden until then, then back if still outdated. Saved as
  `snoozed[id] = date`, next to `skipped` and `ignored` in `Choices`.
- **A visible ⋯ button** on each row (on hover, so the list stays calm) with: Snooze ▸, Skip this version,
  Never update, Include betas, Release notes, Adopt into Homebrew.
- Settings: one line, "3 hidden (1 snoozed, 1 skipped, 1 never)" with **Show again**, as today.
- The count in the header and the closed-notch alert only count what's visible.

## 4. Keep apps out of Adopt

**Asked:** "Some apps, like BTT and some others that were listed in Updater with the ability to adopt them to HB,
need to be ignored so they update on their own or through their own updater. Some apps warn about not adopting
them to HB." Examples: BetterTouchTool, Keychron Assistant, Microsoft Teams, Safari Technology Preview,
Lexibird, and Vehla.

**Today:** Every app that passes the safety checks (plain cask, same app, right folder, not a downgrade) is
offered. Apps that update themselves are offered as **Adopt**, which doesn't replace anything but hands future
updates to Homebrew. For apps with their own updater, that's often not what you want: two updaters for one
app, or a developer who asks you not to.

**Proposal:**
- **Hide apps that update themselves from Adopt by default.** A cask that says `auto_updates true`, or an app
  with its own Sparkle feed, already stays current. A toggle at the top of Adopt, "Show apps that update
  themselves", brings them back. This alone covers most of the list.
- **Never adopt <app>** in each Adopt row's ⋯ menu, saved by bundle ID, listed in settings with **Show again**.
- **A built-in list of apps never offered**, with the reason shown when you hover:
  - **Vehla:** has its own updater, and replacing it while it runs Updater itself is unsafe.
  - **Microsoft Teams:** updated by Microsoft AutoUpdate.
  - **Safari Technology Preview:** updated through System Settings > Software Update.
  - **BetterTouchTool, Keychron Assistant, Lexibird:** reported by the tester; check each, see the table below.
- Keep the list in one place in `UpdaterCore` (bundle IDs plus reason) with tests, so adding an app is a
  one-line change.

## 5. Add a source by hand

**Asked:** "Add the appcast and bundle ID." Another updater app (Floodtide) lets you add sources by hand.

**Today:** Updater finds an app's feed only from `SUFeedURL` in its Info.plist, `app-update.yml` (Electron), the
App Store, or Homebrew's catalogue. Apps that set their feed in code, or aren't in any of these, are listed as
unknown in settings.

**Proposal:**
- In settings, **Unknown apps** gets an **Add source** button per app, with three kinds:
  - **Appcast URL** (Sparkle feed, HTTPS only).
  - **GitHub repository** (`owner/repo`, latest release).
  - **Homebrew cask** (a token, for apps whose name doesn't match).
- Saved by bundle ID, so a renamed or moved app keeps its source.
- Checked once when added. If it doesn't parse, say so right away rather than saving a source that never works.
- Same safety as today: HTTPS only, 12 MB limit, no external XML entities.

## 6. Fresh results after updating elsewhere

**Asked:** "I did just update npm" (outside Updater), and the npm row was still there.

**Today:** Results refresh every 6 hours (4 to 24 in settings), after an update done in Updater, or with the
refresh button.

**Proposal:**
- When the tab opens and the last check is over 10 minutes old, recheck **Homebrew and npm only** (local, a few
  seconds, no `brew update`). Rows that are now current disappear quietly.
- After **Open app** or **App Store**, recheck that app alone when the tab is next opened.

## 7. Don't overload the notch (design rule)

The tester's own words: "...doesn't overload the notch".
- One row per update, as today. Actions live in the row's ⋯ menu, which shows on hover.
- The header keeps at most three controls: **Update all**, Adopt, refresh (settings is the gear).
- New settings go under the gear, grouped: Schedule, Hidden updates, Never adopt, Sources, Live activities.
- No new live activities: the existing "Updates available" alert counts only visible updates.

---

## Special-case apps from the tester

To check on a Mac that has each one installed. Only Microsoft Teams and Vehla are on this Mac.

| App | What the tester wants | To check |
|---|---|---|
| DockDoor Pro | See its beta updates | Beta channel in its feed: confirmed. Item 1 |
| BetterTouchTool | Not offered for Adopt; updates itself | Is the cask `auto_updates`? Does BTT warn against Homebrew? |
| Keychron Assistant | Not offered for Adopt | Its cask and how it updates |
| Microsoft Teams | Not offered for Adopt | Updated by Microsoft AutoUpdate; is the cask plain? |
| Safari Technology Preview | Not offered for Adopt | Apple app (`com.apple.…`); Updater normally skips Apple apps, so find out why it was listed |
| Lexibird | Not offered for Adopt | Its cask and updater |
| Vehla | Not offered for Adopt | Own updater; never offer |

## Questions for the tester

1. Do you have DockDoor's beta updates turned on in DockDoor itself?
2. Which apps warned you about Homebrew, and what did the warning say? A screenshot helps.
3. For Snooze, are 1 day, 3 days and 1 week the right choices?
4. In Floodtide, what did you add by hand for each app: appcast URL, bundle ID, anything else?

## Suggested order

1. **1.4.0, the quick wins:**
   - Update all from one update.
   - Snooze, and the visible ⋯ menu.
   - Hide self-updating apps from Adopt, plus Never adopt and the built-in list.
   - Quick recheck when the tab opens.
2. **1.5.0, sources:**
   - Betas: per-app opt-in, automatic when already on a beta, and the Beta tag.
   - Add a source by hand.
3. **Later:** Open apps to update, and Open App Store Updates.

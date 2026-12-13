# Updater

Checks for out-of-date software a few times a day and lists it in a Notch tab.

## What it checks
| Source | How | The button |
|---|---|---|
| Homebrew formulae and casks | `brew update`, `brew outdated` | **Update** (`brew upgrade`) |
| Global npm packages | `npm outdated -g` | **Update** (`npm install -g name@latest`) |
| App Store apps | Apple's lookup service | opens the App Store |
| Apps with their own feed (Sparkle) | the feed named in the app, or one you added | **Update** (see below), or opens the app |
| Electron apps | their release feed or GitHub releases | opens the app |
| Apps with a GitHub repository you added | its newest release | opens the release page |
| Other apps | Homebrew's online cask catalogue, only when it installs an app with exactly that name, or (for casks that install through a package, such as Microsoft Office and Zoom) names the app's bundle identifier; those are never offered for Adopt | opens the app if the catalogue says it updates itself, otherwise the developer's page |

A Homebrew cask that needs your password can't be finished here; **Copy command** gives you the line to run in
Terminal. Apps no source knows about are listed in settings.

**Update all (N)** installs everything Updater can install itself (Homebrew, npm and Sparkle apps), from one update
up. App Store apps, and apps whose updates can't be checked from outside, send you to the right place instead.

## Sparkle apps
Most Mac apps that update themselves use Sparkle. Updater installs their updates the way Sparkle itself does,
from the app's own feed, and only when every check passes:

1. The feed lists a full download (not a delta or an installer package) over HTTPS, signed with EdDSA.
2. The app carries Sparkle's public key (`SUPublicEDKey`), is signed by a registered developer, isn't from the
   App Store, and sits somewhere Updater may write without a password.
3. The download matches the developer's signature, made with the key inside **your** copy of the app.
4. The new copy (zip, tar or disk image, recognised from its contents) is the same app, passes Apple's strict
   code-signing check for the same developer team, and is newer than yours.
5. Only then is the app quit (as ⌘Q would, so it can ask about unsaved work), swapped for the new copy with two
   renames on the same disk, and reopened in the background if it was open. If the app's own updater was already
   installing a release as it quit, Updater waits for that and doesn't install over it.

If anything fails, nothing is changed. If the swap fails half way, your copy is put straight back. The old copy is
kept in Updater's backups for 7 days. Apps that miss any condition keep **Open app**, which opens the app so its own
updater can install the release; some apps do that quietly, or only when you quit and reopen them. Releases the
developer marks for manual install (`minimumAutoupdateVersion`, a paid upgrade, say) and Apple-silicon-only
releases on an Intel Mac are never installed. Updater never replaces Vehla, the app it runs in.

When the tab opens on a list more than ten minutes old, Homebrew and npm are asked again (offline, a few seconds,
no `brew update`) and each listed app's version is read again, so something you updated elsewhere drops off.
Anything you click first takes priority over this refresh.

## Each update's ⋯ menu
Shown when the pointer is over a row (right-click works too):
- **Snooze** for 1 day, 3 days or 1 week: hidden until then, then back if it's still due.
- **Skip <version>**: hidden until a newer version comes out.
- **Never update <app>**.
- **Include betas** for apps with a feed of their own (see below), **Release notes**, and **Adopt into
  Homebrew** where it applies.

Settings shows how many are hidden of each kind, with **Show again**.

## Betas
Releases in a beta channel, or numbered like one (`1.9.5b2`, `2.0.0-beta.1`, `3.1rc1`), are left out unless:
- you choose **Include betas** for the app (row menu, or **Betas > Add app** in settings), or
- the app is already running a beta, so someone on 1.9.5b1 hears about 1.9.5b2 and 1.9.5.

A beta row is tagged **Beta**. Ordering follows Sparkle: alpha, then beta, then preview, then release candidate,
then the release (`1.9.5b2 < 1.9.5rc1 < 1.9.5`).

## Add a source by hand
Apps Updater knows nothing about are listed under **No update information** in settings, each with **Add source**.
Type one of:
- a Sparkle feed address (`https://…/appcast.xml`; HTTPS only),
- a GitHub repository (`owner/repo`, or its address),
- a Homebrew cask name, for apps whose cask goes by another name.

It's tried straight away and saved only if it works, by bundle identifier, so it follows the app if it moves.
**Added sources** in settings lists them, with a button to remove each.

## Homebrew take-over (Adopt)
The **box** button next to refresh opens the **Adopt** page (back arrow to return). Every check looks at all your apps,
not only the ones with updates; the page's own refresh checks them again without `brew update`. Apps you installed
by hand that are also in Homebrew's catalogue are listed there, except:
- **Apps that update themselves** (the cask says so, or the app has its own feed), unless you switch on **Apps that
  update themselves** at the top of the page. They already stay current, and two updaters for one app helps no one.
- **Apps you chose Never adopt for**, from the row's ⋯ menu. Settings lists them, each with **Allow**.
- **Apps that must never be adopted**: Vehla, Microsoft Teams, Microsoft AutoUpdate, Safari Technology Preview,
  BetterTouchTool and Keychron Assistant, each with its reason (hover the list in settings). They're one line each
  in `AdoptPolicy.exceptions`.

- **Adopt** (`brew install --cask --adopt`) makes Homebrew manage the app without changing it. Homebrew allows
  this for apps that update themselves, or ones already on its exact version.
- **Brew update** (`brew install --cask --force`) is offered when an app that doesn't update itself is behind:
  Homebrew's newer copy replaces the app after you confirm. Preferences and data are not touched.

## Safety
- **Nothing is replaced without a copy.** Before Brew update, the app is copied aside (a free copy-on-write
  clone on APFS). If Homebrew fails, times out or leaves the app incomplete, the old copy is put back. Copies
  are kept for 7 days in the extension's data folder (`Backups`).
- **An open app is never replaced** by Homebrew; you're asked to quit it. A Sparkle app is asked to quit, and
  reopened afterwards.
- **Only apps exactly where Homebrew installs them** (`/Applications/<name>.app`, renames included) are offered,
  so Homebrew can't install a second copy beside yours.
- **Only plain casks**: ones that just copy an app (and maybe link a command). Casks with installer packages,
  scripts, system extensions or other casks they bring along are never offered. NordVPN and Tailscale are
  examples.
- **Never a downgrade or a different app**: not when your copy is a newer beta, not when the version numbers
  use different schemes (a date against a release number), and Brew update only when the cask names the app's
  bundle identifier.
- **No passwords**: tools run without a terminal and without any password helper, so a step that needs your
  password fails and says so; **Copy command** gives the line to run in Terminal.
- Commands are run directly with fixed arguments, never through a shell, and names are checked first.
- Every tool has a time limit and is stopped if it overruns. Feeds are read over HTTPS only (redirects
  included), up to 12 MB, and feed XML never loads external entities. A server that answers with the whole file as a
  "partial" response (206) is read too; a real part of a file never is.
- Failures are explained in words (password needed, macOS App Management permission, download failed, version
  mismatch), and the rest of a batch still runs.

- **Saves never reset by surprise.** Each setting and choice is read on its own, so a save from an older version,
  or one damaged part, costs only that part. A save that can't be read at all is kept as `updater.unreadable.json`.
- A Homebrew or npm check that fails keeps the rows it had, rather than reading as "nothing to update".

## Live activities
Under the tab's gear, **Live activities in the closed Notch** turns them all off, or choose each kind: an alert
when new updates are found, and progress while something is updating. The tab works the same either way.

## Resources
One sleeping task until the next check (every 6 hours by default; 4, 8, 12 or 24 in settings). Command-line tools
run at low priority. Nothing polls in between.

## Privacy
To find versions it contacts each app's own update server, Apple, formulae.brew.sh, GitHub, and whatever Homebrew
and npm contact. They learn which software is being asked about. Nothing else is sent.

## Develop
`swift test` covers version comparison (betas included), every parser, snoozing, the Adopt rules, hand-added
sources, the quick refresh, reading old and damaged saves, the scheduler and the command runner.
`UPDATER_LIVE=1 swift test` also tries real feeds, GitHub, the cask catalogue and Homebrew. `./build.sh` builds
`dist/Updater`.

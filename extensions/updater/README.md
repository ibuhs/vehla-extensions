# Updater

Checks for out-of-date software a few times a day and lists it in a Notch tab.

## What it checks
| Source | How | The button |
|---|---|---|
| Homebrew formulae and casks | `brew update`, `brew outdated` | **Update** (`brew upgrade`) |
| Global npm packages | `npm outdated -g` | **Update** (`npm install -g name@latest`) |
| App Store apps | Apple's lookup service | opens the App Store |
| Apps with their own feed (Sparkle) | the feed named in the app | opens the app |
| Electron apps | their release feed or GitHub releases | opens the app |
| Other apps | Homebrew's online cask catalogue, only when it installs an app with exactly that name | opens the app if the catalogue says it updates itself, otherwise the developer's page |

It never downloads or replaces an application itself. A Homebrew cask that needs your password can't be finished
here; **Copy command** gives you the line to run in Terminal. Apps no source knows about are listed in settings.

## Homebrew take-over (Adopt)
The **box** button next to refresh opens the **Adopt** page (back arrow to return). Every check looks at all your apps,
not only the ones with updates; the page's own refresh checks them again without `brew update`. Apps you installed
by hand that are also in Homebrew's catalogue are listed there.
- **Adopt** (`brew install --cask --adopt`) makes Homebrew manage the app without changing it. Homebrew allows
  this for apps that update themselves, or ones already on its exact version.
- **Brew update** (`brew install --cask --force`) is offered when an app that doesn't update itself is behind:
  Homebrew's newer copy replaces the app after you confirm. Preferences and data are not touched.

## Safety
- **Nothing is replaced without a copy.** Before Brew update, the app is copied aside (a free copy-on-write
  clone on APFS). If Homebrew fails, times out or leaves the app incomplete, the old copy is put back. Copies
  are kept for 7 days in the extension's data folder (`Backups`).
- **An open app is never replaced**; you're asked to quit it.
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
  included), up to 12 MB, and feed XML never loads external entities.
- Failures are explained in words (password needed, macOS App Management permission, download failed, version
  mismatch), and the rest of a batch still runs.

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
`swift test` covers version comparison, every parser, the scheduler and the command runner. `./build.sh` builds
`dist/Updater`.

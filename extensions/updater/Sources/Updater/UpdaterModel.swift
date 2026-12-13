import AppKit
import NotchKit
import SwiftUI
import UpdaterCore
import VehlaNotchSDK

@MainActor
final class UpdaterModel: ObservableObject {
    @Published private(set) var settings = UpdaterSettings()
    @Published private(set) var choices = Choices()
    @Published private(set) var rules = AppRules()
    /// The app whose new source is being tried, and what trying it said.
    @Published private(set) var testingSource: String?
    @Published private(set) var sourceMessage: (path: String, text: String, ok: Bool)?
    @Published private(set) var report: ScanReport?
    @Published private(set) var checking: String?
    @Published private(set) var updating: String?
    @Published private(set) var queued: Set<String> = []
    @Published private(set) var failure: Failure?
    @Published private(set) var status: String?
    /// An app waiting for you to agree to it being replaced.
    @Published private(set) var confirming: Adoptable?

    private var announced: Set<String> = []
    private var notch: VehlaNotch?
    private var store: NKJSONStore<UpdaterSave>?
    private var loop: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var upgradeTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    private var appTask: Task<Void, Never>?
    /// Counts checks, so one that was cancelled or replaced can't overwrite a newer one when it finishes.
    private var generation = 0
    private var quickRefreshing = false
    private var lastQuick: Date?
    private var queue: [Update] = []
    private let icons = NSCache<NSString, NSImage>()
    private var runner: Runner?

    var updates: [Update] { choices.visible(report?.updates ?? []) }
    /// What the Adopt page offers: never the built-in exceptions or apps you kept out, and apps that update
    /// themselves only when you ask.
    var adoptable: [Adoptable] { AdoptPolicy.visible(report?.adoptable ?? [], rules: rules) }
    /// Apps left off the Adopt page because they update themselves.
    var selfUpdatingCount: Int {
        var hiding = rules
        hiding.showSelfUpdating = false
        return (report?.adoptable ?? []).filter { AdoptPolicy.hiddenBecause($0, rules: hiding) == .updatesItself }.count
    }
    func offer(for update: Update) -> Adoptable? { adoptable.first { $0.path == update.appPath } }

    /// The ones Updater can install itself.
    var oneClick: [Update] { updates.filter(\.isOneClick) }

    /// What "Update all" covers, in words.
    var updateAllHelp: String {
        let others = updates.count - oneClick.count
        var text = "Updates \(oneClick.count) here."
        if oneClick.contains(where: { if case .sparkleInstall = $0.action { return true } else { return false } }) {
            text += " Apps that are open are quit and reopened."
        }
        return others == 0 ? text : text + " The other \(others) update in their own app or the App Store."
    }

    /// What the row's button does, in words.
    func actionHelp(_ update: Update) -> String {
        switch update.action {
        case .sparkleInstall:
            return "Downloads \(update.latest) from \(update.name)'s own update feed, checks the developer's signature, "
                + "and replaces your copy. If it's open, it's quit and reopened. The old copy is kept for \(Runner.backupDays) days."
        case .openApp:
            return "Opens \(update.name) so its own updater can install \(update.latest). Some apps update quietly, "
                + "or only when you quit and reopen them."
        case .brewUpgrade(let name, _): return "Runs brew upgrade \(name)"
        case .npmInstall(let name): return "Runs npm install --global \(name)@latest"
        case .openURL(let url): return url.scheme == "macappstore" ? "Opens the App Store" : "Opens the download page"
        case .brewAdopt, .brewReplace: return ""
        }
    }

    /// Betas are on for this app, by your choice or because it is already running one.
    func betasOn(_ update: Update) -> Bool {
        guard let id = update.bundleID else { return false }
        return rules.includesBetas(bundleID: id, installed: update.installed)
    }

    /// The beta choice only means something for apps with a feed of their own.
    func canChooseBetas(_ update: Update) -> Bool {
        guard update.bundleID != nil, update.appPath != nil else { return false }
        switch update.source {
        case .sparkle, .electron, .github: return true
        case .brewFormula, .brewCask, .npm, .appStore, .caskIndex: return false
        }
    }

    /// A readable name for an app known only by its bundle identifier.
    func appName(_ key: String) -> String {
        let report = report
        if let app = (report?.feedApps ?? []).first(where: { $0.bundleID == key }) ?? (report?.unknownApps ?? []).first(where: { $0.bundleID == key }) {
            return app.name
        }
        if let item = (report?.adoptable ?? []).first(where: { $0.ruleKey == key }) { return item.name }
        if let update = (report?.updates ?? []).first(where: { $0.bundleID == key }) { return update.name }
        if key.hasPrefix("/") { return ((key as NSString).lastPathComponent as NSString).deletingPathExtension }
        return key
    }

    // MARK: Lifecycle

    func start(_ notch: VehlaNotch) {
        self.notch = notch
        icons.countLimit = 60
        let store = NKJSONStore<UpdaterSave>(directory: notch.dataDirectory, name: "updater.json")
        self.store = store
        if let saved = store.load() {
            settings = saved.settings; choices = saved.choices; rules = saved.rules; report = saved.report
            announced = saved.announced
            choices.prune()
        } else if FileManager.default.fileExists(atPath: store.url.path) {
            // Unreadable: kept aside rather than overwritten, so nothing is lost for good.
            let aside = store.url.deletingLastPathComponent().appendingPathComponent("updater.unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: store.url, to: aside)
        }
        let runner = Runner(brew: Tools.brew, npm: Tools.npm,
                            backups: notch.dataDirectory.appendingPathComponent("Backups", isDirectory: true),
                            isRunning: { path in await MainActor.run { Self.isRunning(path) } },
                            quit: { path in await Self.quit(path) },
                            launch: { path in await Self.launch(path) })
        self.runner = runner
        Task.detached(priority: .background) { runner.pruneBackups() }
        schedule()
    }

    /// Vehla keeps this object when the extension is turned off and on again, so everything in flight is reset.
    /// A tool that is already running is left to finish: stopping Homebrew half way through moving an app is
    /// worse than letting it complete.
    func stop() {
        loop?.cancel(); scanTask?.cancel(); upgradeTask?.cancel(); statusTask?.cancel(); appTask?.cancel()
        loop = nil; scanTask = nil; upgradeTask = nil; statusTask = nil; appTask = nil
        generation += 1
        queue = []; queued = []; updating = nil; checking = nil; confirming = nil; status = nil
        quickRefreshing = false; testingSource = nil; sourceMessage = nil
        save()
        icons.removeAllObjects()
        notch?.end("updates"); notch?.end("progress")
        notch = nil
    }

    /// One sleeping task until the next check is due; nothing else runs in between.
    private func schedule() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // A list saved by an older version lacks what this one shows (what can be adopted, which apps have
                // feeds): check again soon.
                let current = self.report?.feedApps != nil
                let wait = Schedule.wait(lastCheck: current ? self.report?.date : nil, everyHours: self.settings.everyHours)
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(min(600, wait / 10)))
                if Task.isCancelled { return }
                self.check()
                await self.scanTask?.value
                // A check that didn't produce a report shouldn't be retried at once.
                if self.report == nil { try? await Task.sleep(for: .seconds(3600)) }
            }
        }
    }

    private func save() {
        store?.save(UpdaterSave(settings: settings, choices: choices, rules: rules, report: report, announced: announced))
    }

    // MARK: Checking

    /// - Parameter refreshHomebrew: false for the quick re-check after updating, which doesn't need `brew update`.
    /// The Adopt page's own check: every app, without `brew update`, which adopting doesn't need.
    func checkForAdoption() { check(byHand: true, refreshHomebrew: false, forAdoption: true) }

    func check(byHand: Bool = false, refreshHomebrew: Bool = true, forAdoption: Bool = false) {
        // The quick refresh is only a courtesy: anything you ask for comes first.
        cancelQuickRefresh()
        guard scanTask == nil, upgradeTask == nil, notch != nil else {
            if byHand { flash(upgradeTask != nil ? "Finish updating first" : "Already checking") }
            return
        }
        checking = "Checking…"
        let options = settings.sources, rules = rules
        generation += 1
        let run = generation
        scanTask = Task { [weak self] in
            let result = await Scanner().scan(options, rules: rules, refreshHomebrew: refreshHomebrew) { source in
                Task { @MainActor in if self?.checking != nil, self?.generation == run { self?.checking = "Checking \(source)…" } }
            }
            guard let self, self.generation == run, !Task.isCancelled else { return }
            self.checking = nil
            self.scanTask = nil
            self.report = result
            self.announce()
            self.save()
            if forAdoption {
                let count = self.adoptable.count
                self.flash(count == 0 ? "Nothing new to adopt" : "\(count) app\(count == 1 ? "" : "s") can be adopted")
            } else if byHand {
                self.flash(self.updates.isEmpty ? "Everything is up to date" : "\(self.updates.count) to update")
            }
        }
    }

    /// When the tab opens on a list more than ten minutes old: Homebrew and npm again (a few seconds, offline),
    /// and each listed app's version, so something you updated elsewhere drops off.
    func tabShown() {
        choices.prune()
        guard let report, scanTask == nil, upgradeTask == nil, notch != nil else { return }
        let now = Date()
        let last = max(report.date, lastQuick ?? .distantPast)
        // A clock that moved backwards counts as stale too.
        guard now.timeIntervalSince(last) > 600 || last > now.addingTimeInterval(60) else { return }
        lastQuick = now
        quickRefreshing = true
        checking = "Refreshing…"
        let options = settings.sources
        generation += 1
        let run = generation
        scanTask = Task { [weak self] in
            let fresh = await Scanner().quick(options, previous: report)
            guard let self, self.generation == run, !Task.isCancelled else { return }
            self.quickRefreshing = false
            self.checking = nil
            self.scanTask = nil
            self.report = fresh
            // You're looking at the list, so nothing new needs announcing in the closed Notch.
            self.announce(show: false)
            self.save()
        }
    }

    private func cancelQuickRefresh() {
        guard quickRefreshing else { return }
        quickRefreshing = false
        generation += 1
        scanTask?.cancel()
        scanTask = nil
        checking = nil
    }

    /// Looks at one app again and puts what it found in the list, keeping Homebrew's rows for it.
    private func recheck(_ path: String) {
        guard notch != nil else { return }
        cancelQuickRefresh()
        let options = settings.sources, rules = rules
        appTask?.cancel()
        appTask = Task { [weak self] in
            let result = await Scanner().single(path, options: options, rules: rules)
            guard let self, !Task.isCancelled else { return }
            self.appTask = nil
            // A full check that started meanwhile has the newer answer.
            if self.scanTask == nil, var report = self.report, let result {
                let ownRows = report.updates.filter { $0.appPath == path && ![.brewFormula, .brewCask, .npm].contains($0.source) }
                report.updates.removeAll { row in ownRows.contains { $0.id == row.id && $0.source == row.source } }
                report.updates = Results.merge(report.updates + [result.update].compactMap { $0 }, caskApps: [:])
                report.adoptable = (report.adoptable ?? []).filter { $0.path != path } + [result.adoptable].compactMap { $0 }
                report.adoptable?.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                report.unknownApps = (report.unknownApps ?? []).filter { $0.path != path } + (result.isUnknown ? [result.app.ref] : [])
                report.unknownApps?.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                report.unknown = report.unknownApps?.map(\.name) ?? report.unknown
                report.feedApps = (report.feedApps ?? []).filter { $0.path != path } + (result.hasFeed ? [result.app.ref] : [])
                report.feedApps?.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                report.problems.removeAll { $0.hasPrefix(result.app.name + ":") }
                if let problem = result.problem { report.problems.append(problem) }
                self.report = report
                self.save()
            }
        }
    }

    private func announce(show: Bool = true) {
        let current = updates
        let new = Results.unannounced(current, announced: announced)
        // Forget versions that are gone, so the list doesn't grow forever.
        announced = announced.intersection(Results.keys(current)).union(Results.keys(current))
        guard show, settings.activities.showsNewUpdates, !new.isEmpty else { return }
        let names = new.prefix(3).map(\.name).joined(separator: ", ")
        notch?.show(VehlaNotchActivity(
            id: "updates", systemImage: new.contains(where: \.critical) ? "exclamationmark.shield.fill" : "arrow.down.circle.fill",
            title: "\(current.count) update\(current.count == 1 ? "" : "s")",
            detail: Self.cut(names, 70), duration: 45,
            buttons: [VehlaNotchActivityButton(id: "show", title: "Show", systemImage: "list.bullet")]))
    }

    // MARK: Updating

    func perform(_ update: Update) {
        switch update.action {
        case .brewUpgrade, .npmInstall, .brewAdopt, .sparkleInstall: enqueue([update])
        case .brewReplace: break      // only after you confirm, through `confirmReplace`
        case .openApp(let path):
            // Only ever an application bundle, never a script or document that might run something.
            let url = URL(fileURLWithPath: path)
            guard path.hasSuffix(".app"), (try? url.resourceValues(forKeys: [.isApplicationKey]))?.isApplication == true else {
                flash("\(update.name) isn't there any more. Check again.")
                return
            }
            NSWorkspace.shared.open(url)
            flash("Opened \(update.name). No update window? Quit it and open it again.")
        case .openURL(let url):
            guard url.scheme == "https" || url.scheme == "macappstore" else { return }
            NSWorkspace.shared.open(url)
        }
    }

    func updateAll() { enqueue(oneClick) }

    // MARK: Homebrew take-over

    func adopt(_ item: Adoptable) {
        // Never, whatever an older saved list says.
        guard AdoptPolicy.exception(bundleID: item.bundleID, name: item.name) == nil else {
            flash("\(item.name) isn't adopted: it updates its own way")
            return
        }
        if item.method == .adopt { enqueue([item.asUpdate]) } else { confirming = item }
    }

    /// Everything on the Adopt page that can be adopted without replacing anything.
    func adoptAll() { enqueue(adoptable.filter { $0.method == .adopt }.map(\.asUpdate)) }

    func cancelReplace() { confirming = nil }

    func confirmReplace() {
        guard let item = confirming else { return }
        if Self.isRunning(item.path) {
            flash("Quit \(item.name) first")
            return
        }
        confirming = nil
        enqueue([item.asUpdate])
    }

    static func isRunning(_ path: String) -> Bool {
        let target = URL(fileURLWithPath: path).standardizedFileURL
        return NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.standardizedFileURL == target }
    }

    /// Asks the app to quit, as ⌘Q would (so it can ask about anything unsaved), and waits up to 20 seconds.
    static func quit(_ path: String) async -> Bool {
        let target = URL(fileURLWithPath: path).standardizedFileURL
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL == target }
        for app in running { app.terminate() }
        for _ in 0 ..< 80 {
            if running.allSatisfy(\.isTerminated) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return running.allSatisfy(\.isTerminated)
    }

    /// Opens an updated app again, behind what you're doing.
    static func launch(_ path: String) async {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration)
    }

    private func enqueue(_ items: [Update]) {
        cancelQuickRefresh()
        guard scanTask == nil else { flash("Wait for the check to finish"); return }
        guard let runner else { return }
        for item in items where !queued.contains(item.id) {
            queued.insert(item.id)
            queue.append(item)
        }
        failure = nil
        guard upgradeTask == nil, !queue.isEmpty else { return }
        upgradeTask = Task { [weak self] in
            var done = 0, last: String?
            while let self, !Task.isCancelled, !self.queue.isEmpty {
                let item = self.queue.removeFirst()
                self.updating = item.name
                if self.settings.activities.showsProgress {
                    self.notch?.show(VehlaNotchActivity(id: "progress", systemImage: "arrow.down.circle",
                                                        title: "Updating \(Self.cut(item.name, 40))", duration: 1800))
                }
                switch await runner.perform(item) {
                case .done(let message):
                    done += 1; last = message
                    self.applySuccess(item)
                case .failed(let failure):
                    // The first failure stays on screen; the rest of the queue still runs.
                    if self.failure == nil { self.failure = failure }
                }
                self.queued.remove(item.id)
            }
            guard let self, !Task.isCancelled else { return }
            self.updating = nil
            self.upgradeTask = nil
            self.save()
            if self.failure == nil, let last { self.flash(done == 1 ? last : "Updated \(done)") }
            if self.settings.activities.showsProgress {
                self.notch?.show(VehlaNotchActivity(
                    id: "progress", systemImage: self.failure == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                    title: self.failure.map { "\($0.update.name) didn't update" } ?? "Updated \(done)", duration: 6))
            }
            // What is installed has changed: look again (without `brew update`, so it's quick).
            if done > 0 { self.check(refreshHomebrew: false) }
        }
    }

    private func applySuccess(_ update: Update) {
        let app = update.appPath
        switch update.action {
        case .brewAdopt:
            // Nothing on disk changed, so a pending update is still pending.
            report?.adoptable?.removeAll { $0.path == app }
        case .brewReplace:
            report?.adoptable?.removeAll { $0.path == app }
            report?.updates.removeAll { $0.appPath == app }
        default:
            report?.updates.removeAll { $0.id == update.id }
        }
    }

    func copyFailedCommand() {
        guard let failure else { return }
        guard !failure.command.isEmpty else { self.failure = nil; return }
        let copied = notch?.copy(failure.command) ?? false
        flash(copied ? "Copied. Paste it into Terminal." : "Clipboard not allowed")
        self.failure = nil
    }

    func dismissFailure() { failure = nil }

    // MARK: Choices and settings

    func ignore(_ update: Update) { choices.ignored.insert(update.id); save(); flash("\(update.name) will be left alone") }
    func skip(_ update: Update) { choices.skipped[update.id] = update.latest; save(); flash("Skipped \(update.latest)") }
    func snooze(_ update: Update, _ length: Snooze) {
        choices.snooze(update.id, length)
        save()
        flash("\(update.name) is snoozed for \(length.title)")
    }
    func restoreHidden() { choices = Choices(); save() }

    /// Asks for (or stops asking for) an app's betas, then looks at that app again.
    func toggleBetas(_ update: Update) {
        guard let id = update.bundleID, let path = update.appPath else { return }
        setBetas(id, path: path, name: update.name, on: !rules.betas.contains(id))
    }

    func setBetas(_ bundleID: String, path: String?, name: String, on: Bool) {
        if on { rules.betas.insert(bundleID) } else { rules.betas.remove(bundleID) }
        save()
        flash(on ? "Betas on for \(name)" : "Betas off for \(name)")
        if let path { recheck(path) }
    }

    func neverAdopt(_ item: Adoptable) {
        rules.neverAdopt.insert(item.ruleKey)
        save()
        flash("\(item.name) won't be offered again")
    }

    func allowAdopt(_ key: String) { rules.neverAdopt.remove(key); save() }

    func setShowSelfUpdating(_ on: Bool) { rules.showSelfUpdating = on; save() }

    /// Tries what you typed for an app, and saves it only if it works.
    func addSource(_ text: String, for app: AppRef) {
        sourceMessage = nil
        let source: ManualSource
        switch ManualSource.parse(text) {
        case .success(let parsed): source = parsed
        case .failure(let error):
            sourceMessage = (app.path, error.message, false)
            return
        }
        guard let installed = Apps.read(app.path) else {
            sourceMessage = (app.path, "\(app.name) isn't there any more.", false)
            return
        }
        guard testingSource == nil else { return }
        testingSource = app.path
        Task { [weak self] in
            let outcome = await Scanner().test(source, for: installed)
            guard let self, self.notch != nil else { return }
            self.testingSource = nil
            switch outcome {
            case .failed(let message):
                self.sourceMessage = (app.path, message, false)
            case .works(let latest):
                self.rules.sources[installed.bundleID] = source
                self.save()
                self.sourceMessage = (app.path, "Works: the newest is \(latest)", true)
                self.recheck(app.path)
            }
        }
    }

    func removeSource(_ bundleID: String) {
        rules.sources[bundleID] = nil
        save()
        flash("Source removed")
        if let path = path(for: bundleID) { recheck(path) }
    }

    private func path(for bundleID: String) -> String? {
        let refs = (report?.feedApps ?? []) + (report?.unknownApps ?? [])
        return refs.first { $0.bundleID == bundleID }?.path
            ?? report?.updates.first { $0.bundleID == bundleID }?.appPath
    }

    func clearSourceMessage() { sourceMessage = nil }
    func openNotes(_ url: URL) { if url.scheme == "https" { NSWorkspace.shared.open(url) } }

    func change(_ edit: (inout UpdaterSettings) -> Void) {
        var next = settings
        edit(&next)
        guard next != settings else { return }
        let rescheduled = next.everyHours != settings.everyHours
        settings = next
        // Switching one off also clears what is showing now.
        if !next.activities.showsNewUpdates { notch?.end("updates") }
        if !next.activities.showsProgress { notch?.end("progress") }
        save()
        if rescheduled { schedule() }
    }

    func activityAction(_ activityID: String, _ actionID: String) { notch?.openTab("updater") }

    func tabHidden() { icons.removeAllObjects() }

    /// A small copy of an app's icon: the original can be several megabytes of pixels.
    func icon(for path: String) -> NSImage {
        if let cached = icons.object(forKey: path as NSString) { return cached }
        let full = NSWorkspace.shared.icon(forFile: path)
        var rect = CGRect(x: 0, y: 0, width: 40, height: 40)
        let small = NSImage(size: NSSize(width: 20, height: 20))
        if let source = full.cgImage(forProposedRect: &rect, context: nil, hints: nil),
           let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.interpolationQuality = .high
            context.draw(source, in: CGRect(x: 0, y: 0, width: 40, height: 40))
            if let image = context.makeImage() { small.addRepresentation(NSBitmapImageRep(cgImage: image)) }
        }
        icons.setObject(small, forKey: path as NSString)
        return small
    }

    private func flash(_ message: String) {
        status = message
        statusTask?.cancel()
        statusTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self.status = nil }
        }
    }

    static func cut(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }
}

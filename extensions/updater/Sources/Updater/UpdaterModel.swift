import AppKit
import NotchKit
import SwiftUI
import UpdaterCore
import VehlaNotchSDK

struct UpdaterSettings: Codable, Equatable, Sendable {
    var sources = ScanOptions()
    var everyHours = 6
    var activities = ActivitySettings()
}

struct UpdaterSave: Codable, Sendable {
    var settings = UpdaterSettings()
    var choices = Choices()
    var report: ScanReport?
    var announced: Set<String> = []
}

@MainActor
final class UpdaterModel: ObservableObject {
    @Published private(set) var settings = UpdaterSettings()
    @Published private(set) var choices = Choices()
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
    private var queue: [Update] = []
    private let icons = NSCache<NSString, NSImage>()
    private var runner: Runner?

    var updates: [Update] { choices.visible(report?.updates ?? []) }
    var adoptable: [Adoptable] { report?.adoptable ?? [] }
    func offer(for update: Update) -> Adoptable? { adoptable.first { $0.path == update.appPath } }

    /// The ones Updater can install itself.
    var oneClick: [Update] {
        updates.filter {
            switch $0.action {
            case .brewUpgrade, .npmInstall: return true
            // Taking an app over is asked for one app at a time, never as part of "update all".
            case .brewAdopt, .brewReplace, .openApp, .openURL: return false
            }
        }
    }

    // MARK: Lifecycle

    func start(_ notch: VehlaNotch) {
        self.notch = notch
        icons.countLimit = 60
        let store = NKJSONStore<UpdaterSave>(directory: notch.dataDirectory, name: "updater.json")
        self.store = store
        if let saved = store.load() {
            settings = saved.settings; choices = saved.choices; report = saved.report; announced = saved.announced
        }
        let runner = Runner(brew: Tools.brew, npm: Tools.npm,
                            backups: notch.dataDirectory.appendingPathComponent("Backups", isDirectory: true),
                            isRunning: { path in await MainActor.run { Self.isRunning(path) } })
        self.runner = runner
        Task.detached(priority: .background) { runner.pruneBackups() }
        schedule()
    }

    /// Vehla keeps this object when the extension is turned off and on again, so everything in flight is reset.
    /// A tool that is already running is left to finish: stopping Homebrew half way through moving an app is
    /// worse than letting it complete.
    func stop() {
        loop?.cancel(); scanTask?.cancel(); upgradeTask?.cancel(); statusTask?.cancel()
        loop = nil; scanTask = nil; upgradeTask = nil; statusTask = nil
        queue = []; queued = []; updating = nil; checking = nil; confirming = nil; status = nil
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
                // A list saved by a version before adopting existed has nothing to adopt in it: check again soon.
                let current = self.report?.adoptable != nil || !self.settings.sources.homebrew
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
        store?.save(UpdaterSave(settings: settings, choices: choices, report: report, announced: announced))
    }

    // MARK: Checking

    /// - Parameter refreshHomebrew: false for the quick re-check after updating, which doesn't need `brew update`.
    /// The Adopt page's own check: every app, without `brew update`, which adopting doesn't need.
    func checkForAdoption() { check(byHand: true, refreshHomebrew: false, forAdoption: true) }

    func check(byHand: Bool = false, refreshHomebrew: Bool = true, forAdoption: Bool = false) {
        guard scanTask == nil, upgradeTask == nil, notch != nil else {
            if byHand { flash(upgradeTask != nil ? "Finish updating first" : "Already checking") }
            return
        }
        checking = "Checking…"
        let options = settings.sources
        scanTask = Task { [weak self] in
            let result = await Scanner().scan(options, refreshHomebrew: refreshHomebrew) { source in
                Task { @MainActor in if self?.checking != nil { self?.checking = "Checking \(source)…" } }
            }
            guard let self else { return }
            self.checking = nil
            self.scanTask = nil
            guard !Task.isCancelled else { return }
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

    private func announce() {
        let current = updates
        let new = Results.unannounced(current, announced: announced)
        // Forget versions that are gone, so the list doesn't grow forever.
        announced = announced.intersection(Results.keys(current)).union(Results.keys(current))
        guard settings.activities.showsNewUpdates, !new.isEmpty else { return }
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
        case .brewUpgrade, .npmInstall, .brewAdopt: enqueue([update])
        case .brewReplace: break      // only after you confirm, through `confirmReplace`
        case .openApp(let path):
            // Only ever an application bundle, never a script or document that might run something.
            let url = URL(fileURLWithPath: path)
            guard path.hasSuffix(".app"), (try? url.resourceValues(forKeys: [.isApplicationKey]))?.isApplication == true else {
                flash("\(update.name) isn't there any more. Check again.")
                return
            }
            NSWorkspace.shared.open(url)
            flash("Use \(update.name)'s own updater")
        case .openURL(let url):
            guard url.scheme == "https" || url.scheme == "macappstore" else { return }
            NSWorkspace.shared.open(url)
        }
    }

    func updateAll() { enqueue(oneClick) }

    // MARK: Homebrew take-over

    func adopt(_ item: Adoptable) {
        if item.method == .adopt { enqueue([item.asUpdate]) } else { confirming = item }
    }

    /// Everything that can be adopted without replacing anything.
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

    private func enqueue(_ items: [Update]) {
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
    func restoreHidden() { choices = Choices(); save() }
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

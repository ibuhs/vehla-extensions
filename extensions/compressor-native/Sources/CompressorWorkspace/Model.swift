import AppKit
import SwiftUI
import VehlaNativeUISDK

struct FileItem: Identifiable {
    enum State {
        case pending
        case working(Double)
        case done(CompressionResult)
    }

    let id = UUID()
    let url: URL
    let isDirectory: Bool
    let kind: MediaKind
    var size: Int64
    /// For folders: files that "Compress each file" would process, and the largest one.
    var fileCount = 1
    var largestFile: Int64 = 0
    var folderMode: FolderMode = .zip
    /// Compressor's own copy of content dropped from another app (such as Photos).
    var isImported = false
    var state: State = .pending

    var name: String { url.lastPathComponent }
    var compressesContents: Bool { isDirectory && folderMode == .contents }

    var typeLabel: String {
        isDirectory ? "Folder · \(fileCount) file\(fileCount == 1 ? "" : "s")"
            : isImported ? "\(kind.label) · copied from another app" : kind.label
    }

    var fraction: Double {
        switch state {
        case .pending: 0
        case .working(let value): value
        case .done: 1
        }
    }

    var isPending: Bool { if case .pending = state { true } else { false } }
    var isFailed: Bool { if case .done(let r) = state { r.isFailure } else { false } }
    var hasErrorDetails: Bool {
        if case .done(let r) = state { r.isFailure || !r.fileFailures.isEmpty } else { false }
    }
}

@MainActor
final class ThemeBox: ObservableObject {
    @Published private(set) var theme: VehlaWorkspaceTheme
    init(theme: VehlaWorkspaceTheme) { self.theme = theme }
    func update(_ theme: VehlaWorkspaceTheme) { self.theme = theme }
}

/// Everything remembered between sessions.
struct Settings {
    var destination: URL?
    var tinted = false
    var quality: QualityPreset = .balanced
    var hideOptionalHint = false
    var fastVideo = false
    var trashOriginals = false
    var folderMode: FolderMode = .zip

    private static func url(_ directory: URL) -> URL { directory.appendingPathComponent("state.json") }

    static func load(from directory: URL) -> Settings {
        var settings = Settings()
        guard let data = try? Data(contentsOf: url(directory)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return settings }
        if let path = object["destination"] as? String {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                settings.destination = URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        settings.tinted = object["tinted"] as? Bool ?? false
        settings.quality = (object["quality"] as? String).flatMap(QualityPreset.init(rawValue:)) ?? .balanced
        settings.hideOptionalHint = object["hideOptionalHint"] as? Bool ?? false
        settings.fastVideo = object["fastVideo"] as? Bool ?? false
        settings.trashOriginals = object["trashOriginals"] as? Bool ?? false
        settings.folderMode = (object["folderMode"] as? String).flatMap(FolderMode.init(rawValue:)) ?? .zip
        return settings
    }

    func save(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var object: [String: Any] = [
            "tinted": tinted, "quality": quality.rawValue, "hideOptionalHint": hideOptionalHint,
            "fastVideo": fastVideo, "trashOriginals": trashOriginals, "folderMode": folderMode.rawValue,
        ]
        if let destination { object["destination"] = destination.path }
        if let data = try? JSONSerialization.data(withJSONObject: object) {
            try? data.write(to: Self.url(directory), options: .atomic)
        }
    }
}

@MainActor
final class CompressorModel: ObservableObject {
    enum Phase { case idle, running, finished }

    @Published private(set) var items: [FileItem] = []
    @Published var openWhenDone = true
    @Published private(set) var settings: Settings
    /// A problem to show above the footer, such as not enough free space.
    @Published private(set) var notice: String?
    /// Required tools that aren't installed, so the window can say so up front.
    @Published private(set) var missingRequired: [Dependency] = []
    @Published private(set) var missingOptional: [Dependency] = []
    @Published private(set) var homebrewAvailable = true
    @Published private(set) var phase: Phase = .idle

    var destination: URL? { settings.destination }
    var tinted: Bool { settings.tinted }
    var quality: QualityPreset { settings.quality }
    var hideOptionalHint: Bool { settings.hideOptionalHint }
    var fastVideo: Bool { settings.fastVideo }
    var trashOriginals: Bool { settings.trashOriginals }

    private let context: VehlaWorkspaceContext
    private let toolFinder: (String) -> String?
    private let engineToolFinder: @Sendable (String) -> String?
    private let confirmTrash: () -> Bool
    private let trashAction: @Sendable (URL) throws -> Void
    private var task: Task<Void, Never>?
    private var control = BatchControl()
    /// The Trash setting the running batch was started with; the live toggle may differ.
    private var runTrashOriginals = false
    /// Held while a batch runs so the Mac doesn't idle-sleep mid-compression.
    private var keepAwake: NSObjectProtocol?

    // Bookkeeping for the running batch: which job belongs to which row.
    private var runIDs: [UUID] = []
    private var unitOwners: [UUID] = []
    private var unitSources: [URL] = []
    private var unitSizes: [Int64] = []
    private var unitProgress: [Double] = []
    private var unitResults: [Int: CompressionResult] = [:]
    private var ownerUnits: [UUID: [Int]] = [:]
    private var ownerCreatedDirs: [UUID: [URL]] = [:]

    init(
        context: VehlaWorkspaceContext,
        toolFinder: @escaping (String) -> String? = { Tools.find($0) },
        engineToolFinder: @escaping @Sendable (String) -> String? = Tools.find,
        confirmTrash: @escaping () -> Bool = CompressorModel.askToConfirmTrash,
        trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        self.context = context
        self.toolFinder = toolFinder
        self.engineToolFinder = engineToolFinder
        self.confirmTrash = confirmTrash
        self.trashAction = trash
        settings = Settings.load(from: context.dataDirectory)
        // Copies of dropped items from an earlier session have no row any more.
        try? FileManager.default.removeItem(at: importsDirectory)
        refreshDependencies()
    }

    private var importsDirectory: URL { DropImporter.importsDirectory(in: context.dataDirectory) }

    // MARK: Drops

    /// Accepts anything dropped on the window, copying content from other apps
    /// into Compressor's storage before macOS cleans it up.
    func receive(_ providers: [NSItemProvider]) {
        guard phase != .running else { return }
        let imports = importsDirectory
        for provider in providers {
            DropImporter.receive(provider, into: imports) { outcome in
                Task { @MainActor [weak self] in
                    switch outcome {
                    case .success(let received): self?.addFiles([received.url], imported: received.imported)
                    case .failure(let failure): self?.notice = failure.message
                    }
                }
            }
        }
    }

    /// Deletes Compressor's copy of a dropped item, never anything outside its storage.
    private func discardImport(_ item: FileItem) {
        guard item.isImported else { return }
        let folder = item.url.deletingLastPathComponent().standardizedFileURL
        guard CompressionEngine.isInside(folder, importsDirectory.standardizedFileURL),
              folder != importsDirectory.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Tools

    func refreshDependencies() {
        missingRequired = Dependencies.missing(optional: false, finder: toolFinder)
        missingOptional = Dependencies.missing(optional: true, finder: toolFinder)
        homebrewAvailable = Dependencies.homebrewInstalled(finder: toolFinder)
    }

    func copyInstallCommand(_ dependencies: [Dependency]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Dependencies.installCommand(dependencies), forType: .string)
    }

    func openHomebrewSite() {
        NSWorkspace.shared.open(Dependencies.homebrewURL)
    }

    func dismissOptionalHint() { update { $0.hideOptionalHint = true } }

    // MARK: Derived

    var canStart: Bool {
        phase != .running && destination != nil && items.contains(where: \.isPending)
    }

    var results: [CompressionResult] {
        items.compactMap { if case .done(let r) = $0.state { r } else { nil } }
    }

    var totalSaved: Int64 { results.reduce(0) { $0 + $1.savedBytes } }

    /// Total failed files across all completed rows (including files that failed inside a folder).
    var failedCount: Int { results.reduce(0) { $0 + $1.totalFailedCount } }

    /// Rows whose status is `.failed` and can be re-run with "Retry failed".
    /// Folders that partly failed (`status == .compressed`) are excluded.
    var retryableFailedCount: Int { items.filter(\.isFailed).count }

    var canRetryFailed: Bool {
        phase == .finished && destination != nil && retryableFailedCount > 0
    }

    /// Header summary shown when a batch has finished.
    var headerSummary: String? {
        guard phase == .finished else { return nil }
        switch (totalSaved > 0, failedCount > 0) {
        case (true, true): return "Saved \(Format.bytes(totalSaved)) · \(failedCount) failed"
        case (true, false): return "Saved \(Format.bytes(totalSaved))"
        case (false, true): return "\(failedCount) failed"
        case (false, false): return nil
        }
    }

    /// Plain-text error details for copying to the clipboard.
    func errorDetails(for item: FileItem) -> String? {
        guard case .done(let result) = item.state else { return nil }
        if !result.fileFailures.isEmpty {
            let sorted = result.fileFailures.sorted {
                $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
            }
            var lines = ["Folder: \(item.name)"]
            if let summary = result.message { lines.append("Summary: \(summary)") }
            lines.append("Failed files:")
            for entry in sorted {
                lines.append("- \(entry.relativePath)")
                lines.append("  Reason: \(entry.failure.reason.label)")
                lines.append("  Message: \(entry.failure.message)")
                lines.append("  Suggested fix: \(entry.failure.suggestion)")
                if let toolOutput = entry.failure.toolOutput, !toolOutput.isEmpty {
                    lines.append("  Tool output:")
                    for rawLine in toolOutput.split(separator: "\n", omittingEmptySubsequences: false) {
                        lines.append("    \(rawLine)")
                    }
                }
            }
            return lines.joined(separator: "\n")
        }
        guard result.isFailure else { return nil }
        let failure = result.failure ?? CompressionFailure(
            reason: .other,
            message: result.message ?? "Failed",
            suggestion: "Try compressing the file again or choose a different destination folder."
        )
        return failure.formattedDetails(fileName: item.name)
    }

    func copyErrorDetails(for item: FileItem) {
        guard let details = errorDetails(for: item) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(details, forType: .string)
    }

    static func completionNotification(
        saved: Int64,
        compressed: Int,
        failed: Int,
        cancelledOnly: Bool = false,
        stopped: Bool = false
    ) -> (title: String, body: String) {
        if compressed > 0, failed > 0 {
            return (
                title: "Compressor finished with errors",
                body: "Saved \(Format.bytes(saved)) across \(compressed) item\(compressed == 1 ? "" : "s") · \(failed) failed."
            )
        }
        if compressed > 0 {
            return (
                title: "Compressor finished",
                body: "Saved \(Format.bytes(saved)) across \(compressed) item\(compressed == 1 ? "" : "s")."
            )
        }
        if failed > 0 {
            return (
                title: "Compressor finished with errors",
                body: "\(failed) item\(failed == 1 ? "" : "s") failed to compress."
            )
        }
        if stopped {
            return (
                title: "Compressor stopped",
                body: "The batch was stopped."
            )
        }
        if cancelledOnly {
            return (
                title: "Compressor cancelled",
                body: "Compression was cancelled."
            )
        }
        return (
            title: "Compressor finished",
            body: "Nothing could be made smaller without losing quality."
        )
    }

    private var runItems: [FileItem] { items.filter { runIDs.contains($0.id) } }

    /// The whole batch, weighted by size so a big video counts for more.
    var overallProgress: Double {
        let run = runItems
        let total = run.reduce(0.0) { $0 + Double(max($1.size, 1)) }
        guard total > 0 else { return 0 }
        return run.reduce(0.0) { $0 + Double(max($1.size, 1)) * $1.fraction } / total
    }

    var runCounts: (done: Int, total: Int) {
        let run = runItems
        return (run.filter { if case .done = $0.state { true } else { false } }.count, run.count)
    }

    // MARK: Picking

    func addFiles(_ urls: [URL], imported: Bool = false) {
        guard phase != .running else { return }
        notice = nil
        if phase == .finished {
            items.forEach(discardImport)
            items.removeAll()
            phase = .idle
        }
        for url in urls where !items.contains(where: { $0.url == url }) {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let size = CompressionEngine.size(of: url)
            var item = FileItem(url: url, isDirectory: isDir.boolValue,
                                kind: MediaKind.classify(url, isDirectory: isDir.boolValue), size: size)
            item.largestFile = size
            item.isImported = imported
            if item.isDirectory {
                let stats = FolderExpansion.stats(of: url)
                item.fileCount = stats.files
                item.largestFile = stats.largest
                item.folderMode = settings.folderMode
            }
            items.append(item)
        }
    }

    /// Removes a row at any time. During a batch it also stops that row's
    /// work; files already saved in the destination are kept.
    func remove(_ id: FileItem.ID) {
        notice = nil
        if phase == .running, runIDs.contains(id) {
            control.stop(id)
            runIDs.removeAll { $0 == id }
        }
        if let item = items.first(where: { $0.id == id }) { discardImport(item) }
        items.removeAll { $0.id == id }
        if items.isEmpty, phase == .finished { phase = .idle }
    }

    func setFolderMode(_ id: FileItem.ID, _ mode: FolderMode) {
        guard phase != .running, let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].folderMode = mode
        notice = nil
        update { $0.folderMode = mode } // new folders start with the last choice
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.title = "Choose files to compress"
        panel.prompt = "Add"
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { addFiles(panel.urls) }
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = "Choose the destination folder"
        panel.message = "Compressed files and copies of the originals are saved here."
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if let current = destination { panel.directoryURL = current }
        if panel.runModal() == .OK, let url = panel.url {
            notice = nil
            update { $0.destination = url }
        }
    }

    func setQuality(_ value: QualityPreset) {
        notice = nil
        update { $0.quality = value }
    }

    func setTinted(_ value: Bool) { update { $0.tinted = value } }
    func toggleTint() { setTinted(!tinted) }
    func setFastVideo(_ value: Bool) { update { $0.fastVideo = value } }

    /// Turning this on asks first, because it moves files to the Trash.
    func setTrashOriginals(_ value: Bool) {
        if value, !trashOriginals, !confirmTrash() { return }
        update { $0.trashOriginals = value }
    }

    nonisolated static func askToConfirmTrash() -> Bool {
        MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Move originals to the Trash?"
            alert.informativeText = """
                After a file is compressed, Compressor checks that its copy in the destination folder \
                is identical, then moves the original to the Trash. You can restore it from the Trash \
                until you empty it. Originals are never touched if the destination is the same folder.
                """
            alert.addButton(withTitle: "Turn On")
            alert.addButton(withTitle: "Cancel")
            return alert.runModal() == .alertFirstButtonReturn
        }
    }

    func openDestination() {
        guard let destination else { return }
        NSWorkspace.shared.open(destination)
    }

    func newBatch() {
        guard phase != .running else { return }
        items.forEach(discardImport)
        items.removeAll()
        runIDs = []
        phase = .idle
    }

    private func update(_ change: (inout Settings) -> Void) {
        change(&settings)
        settings.save(to: context.dataDirectory)
    }

    // MARK: Running

    func start() {
        guard canStart, let destination else { return }
        run(items.filter(\.isPending), destination: destination)
    }

    /// Re-queues only rows whose status is `.failed` (not successful or partly-failed
    /// folders) and runs them again with the current settings.
    func retryFailed() {
        guard canRetryFailed, let destination else { return }
        run(items.filter(\.isFailed), destination: destination)
    }

    private func run(_ work: [FileItem], destination: URL) {
        guard !work.isEmpty else { return }
        guard FileManager.default.isWritableFile(atPath: destination.path) else {
            context.showMessage("Vehla can't write to that folder. Choose another destination.")
            return
        }

        if let problem = Preflight.check(
            destinationBytes: work.reduce(0) { $0 + $1.size },
            stagingSizes: work.map { $0.compressesContents ? $0.largestFile : $0.size },
            parallel: BatchRunner.lightConcurrency + 1,
            destination: destination
        ) {
            notice = problem
            return
        }

        notice = nil
        phase = .running
        runIDs = work.map(\.id)
        unitOwners = []; unitSources = []; unitSizes = []; unitProgress = []
        unitResults = [:]; ownerUnits = [:]; ownerCreatedDirs = [:]
        for item in work { setState(item.id, .working(0)) }
        CompressionEngine.resetNameReservations()
        let control = BatchControl()
        self.control = control
        runTrashOriginals = trashOriginals
        keepAwake = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated],
            reason: "Compressing files"
        )

        let options = EngineOptions(quality: quality, fastVideo: fastVideo,
                                    trashOriginals: trashOriginals, toolFinder: engineToolFinder,
                                    trash: trashAction)
        let jobs = work.map { (id: $0.id, url: $0.url, isDirectory: $0.isDirectory,
                               size: $0.size, contents: $0.compressesContents, imported: $0.isImported) }

        task = Task { [weak self] in
            // Listing big folders can take a moment, so do it off the main thread.
            let planned: [(UUID, Result<FolderExpansion.Plan, Error>)] = await Task.detached {
                jobs.map { job in
                    guard job.contents else {
                        let unit = WorkUnit(owner: job.id, source: job.url, isDirectory: job.isDirectory,
                                            destination: destination, size: job.size, imported: job.imported)
                        return (job.id, .success(FolderExpansion.Plan(units: [unit], createdDirectories: [])))
                    }
                    return (job.id, Result { try FolderExpansion.plan(for: job.url, owner: job.id, into: destination) })
                }
            }.value
            guard let model = self else { return }
            let units = model.prepare(planned, destination: destination)
            guard !Task.isCancelled else { model.finish(); return }

            await BatchRunner.run(
                units, options: options, control: control,
                progress: { index, value in Task { @MainActor in model.unitProgressed(index, value) } },
                finished: { index, result in await model.unitFinished(index, result) }
            )
            model.finish()
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Records which job belongs to which row; rows that couldn't be planned fail now.
    private func prepare(_ planned: [(UUID, Result<FolderExpansion.Plan, Error>)], destination: URL) -> [WorkUnit] {
        var units: [WorkUnit] = []
        for (owner, outcome) in planned {
            switch outcome {
            case .success(let plan):
                ownerUnits[owner] = Array(units.count..<(units.count + plan.units.count))
                ownerCreatedDirs[owner] = plan.createdDirectories
                units += plan.units
                if plan.units.isEmpty { completeOwner(owner) }
            case .failure(let error):
                var failed = CompressionResult(status: .failed)
                failed.fail(CompressionFailure.classify(error, destination: destination))
                setState(owner, .done(failed))
            }
        }
        unitOwners = units.map(\.owner)
        unitSources = units.map(\.source)
        unitSizes = units.map(\.size)
        unitProgress = Array(repeating: 0, count: units.count)
        return units
    }

    private func unitProgressed(_ index: Int, _ value: Double) {
        guard index < unitProgress.count, unitResults[index] == nil else { return }
        unitProgress[index] = value
        refreshOwner(unitOwners[index])
    }

    private func unitFinished(_ index: Int, _ result: CompressionResult) {
        guard index < unitProgress.count else { return }
        // A job stopped by Cancel goes back to the queue rather than showing as failed.
        if result.isCancelled { return }
        unitResults[index] = result
        unitProgress[index] = 1
        let owner = unitOwners[index]
        if ownerUnits[owner, default: []].allSatisfy({ unitResults[$0] != nil }) {
            completeOwner(owner)
        } else {
            refreshOwner(owner)
        }
    }

    private func refreshOwner(_ owner: UUID) {
        let indices = ownerUnits[owner, default: []]
        let total = indices.reduce(0.0) { $0 + Double(max(unitSizes[$1], 1)) }
        guard total > 0 else { return }
        let done = indices.reduce(0.0) { $0 + Double(max(unitSizes[$1], 1)) * unitProgress[$1] }
        setState(owner, .working(min(0.99, done / total)))
    }

    private func aggregateFolder(item: FileItem, indices: [Int]) -> CompressionResult {
        let results = indices.compactMap { unitResults[$0] }
        var combined = FolderExpansion.aggregate(results, fileCount: indices.count)
        let base = item.url.standardizedFileURL.path
        var failures: [CompressionResult.FileFailure] = []
        for idx in indices {
            guard let result = unitResults[idx], result.isFailure, idx < unitSources.count else { continue }
            let source = unitSources[idx]
            let full = source.standardizedFileURL.path
            let relative = full.hasPrefix(base + "/")
                ? String(full.dropFirst(base.count + 1))
                : source.lastPathComponent
            let failure = result.failure ?? CompressionFailure(
                reason: .other,
                message: result.message ?? "Failed",
                suggestion: "Try compressing this file again."
            )
            failures.append(CompressionResult.FileFailure(relativePath: relative, failure: failure))
        }
        failures.sort {
            $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
        combined.fileFailures = failures
        return combined
    }

    private func completeOwner(_ owner: UUID) {
        guard let item = items.first(where: { $0.id == owner }) else { return }
        let indices = ownerUnits[owner, default: []]
        let results = indices.compactMap { unitResults[$0] }
        guard item.compressesContents else {
            if let result = results.first {
                setState(owner, .done(result))
                // Only discard Compressor's copy once the original was saved; keep it on failure for retry.
                if result.status != .failed { discardImport(item) }
            }
            return
        }
        var combined = aggregateFolder(item: item, indices: indices)
        if combined.status == .failed {
            // Every file failed; remove empty mirror directories via rmdir so retry doesn't create duplicates.
            FolderExpansion.removeEmptyDirectories(ownerCreatedDirs[owner, default: []])
        }
        // Every mirrored file went to the Trash. The folder itself may follow
        // only if nothing the mirror never received is still inside it.
        if runTrashOriginals, combined.movedToTrash, results.count == indices.count {
            let left = FolderExpansion.leftovers(in: item.url)
            if left.isEmpty {
                if (try? trashAction(item.url)) != nil { combined.trashNote = "Original folder moved to the Trash." }
            } else {
                let names = left.prefix(3).map(\.lastPathComponent).joined(separator: ", ")
                let more = left.count > 3 ? " and \(left.count - 3) more" : ""
                combined.trashNote = (combined.trashNote.map { $0 + " " } ?? "")
                    + "Folder kept: it still has \(left.count) item\(left.count == 1 ? "" : "s") that wasn't copied (\(names)\(more))."
                    .replacingOccurrences(of: "items that wasn't", with: "items that weren't")
            }
        }
        setState(owner, .done(combined))
    }

    func setState(_ id: FileItem.ID, _ state: FileItem.State) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
    }

    private func finish() {
        if let keepAwake { ProcessInfo.processInfo.endActivity(keepAwake) }
        keepAwake = nil

        // Rows that never finished (Cancel) go back to the queue; a folder that
        // was partly done keeps what it finished.
        for item in items where runIDs.contains(item.id) {
            guard case .working = item.state else { continue }
            let indices = ownerUnits[item.id, default: []]
            let results = indices.compactMap { unitResults[$0] }
            if item.compressesContents, !results.isEmpty {
                let combined = aggregateFolder(item: item, indices: indices)
                if combined.status == .failed {
                    FolderExpansion.removeEmptyDirectories(ownerCreatedDirs[item.id, default: []])
                }
                setState(item.id, .done(combined))
            } else {
                if item.compressesContents {
                    FolderExpansion.removeEmptyDirectories(ownerCreatedDirs[item.id, default: []])
                }
                setState(item.id, .pending)
            }
        }
        phase = .finished

        let done = runItems.compactMap { if case .done(let r) = $0.state { r } else { nil } }
        let compressed = done.filter { $0.status == .compressed }.count
        let failed = done.reduce(0) { $0 + $1.totalFailedCount }
        let saved = done.reduce(0) { $0 + $1.savedBytes }
        let stopped = done.isEmpty && runIDs.isEmpty
        let cancelledOnly = done.isEmpty && !runIDs.isEmpty
        let note = Self.completionNotification(
            saved: saved,
            compressed: compressed,
            failed: failed,
            cancelledOnly: cancelledOnly,
            stopped: stopped
        )
        context.notify(title: note.title, body: note.body)
        if openWhenDone, done.contains(where: { $0.status != .failed }) { openDestination() }
    }
}

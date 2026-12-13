import Foundation

// MARK: - File kinds

enum MediaKind: String, Sendable {
    case jpeg, png, heic, webp, pdf, video, generic, skip

    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "webm"]
    private static let compressedExtensions: Set<String> = [
        "zip", "gz", "bz2", "xz", "7z", "rar", "dmg", "docx", "xlsx", "pptx",
        "mp3", "m4a", "aac", "flac", "ogg", "gif",
    ]

    static func classify(_ url: URL, isDirectory: Bool) -> MediaKind {
        if isDirectory { return .generic }
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return .jpeg
        case "png": return .png
        case "heic": return .heic
        case "webp": return .webp
        case "pdf": return .pdf
        case let ext where videoExtensions.contains(ext): return .video
        case let ext where compressedExtensions.contains(ext): return .skip
        default: return .generic
        }
    }

    var label: String {
        switch self {
        case .jpeg, .png, .heic, .webp: "Image"
        case .pdf: "PDF"
        case .video: "Video"
        case .generic: "File"
        case .skip: "Compressed file"
        }
    }

    var symbol: String {
        switch self {
        case .jpeg, .png, .heic, .webp: "photo"
        case .pdf: "doc.richtext"
        case .video: "film"
        case .generic: "doc.zipper"
        case .skip: "doc.fill"
        }
    }
}

// MARK: - Quality

/// How hard to compress. Balanced is the visually-lossless default.
enum QualityPreset: String, CaseIterable, Identifiable, Sendable {
    case smaller, balanced, best

    var id: String { rawValue }

    var label: String {
        switch self {
        case .smaller: "Smaller"
        case .balanced: "Balanced"
        case .best: "Best quality"
        }
    }

    var detail: String {
        switch self {
        case .smaller: "Smallest files, a slight quality trade-off"
        case .balanced: "Recommended: visually lossless"
        case .best: "Highest fidelity, larger files"
        }
    }

    var videoCRF: Int {
        switch self { case .smaller: 28; case .balanced: 24; case .best: 20 }
    }
    /// Apple hardware encoder (hevc_videotoolbox) quality matched to the
    /// software CRF above by SSIM: files come out about 8-28% larger but
    /// encode roughly 6x faster.
    var hardwareVideoQuality: Int {
        switch self { case .smaller: 45; case .balanced: 52; case .best: 62 }
    }
    var jpegQuality: Int {
        switch self { case .smaller: 75; case .balanced: 85; case .best: 92 }
    }
    var heicQuality: Int {
        switch self { case .smaller: 70; case .balanced: 80; case .best: 90 }
    }
    var webpQuality: Int {
        switch self { case .smaller: 75; case .balanced: 85; case .best: 92 }
    }
    /// Ghostscript presets: /ebook downsamples to 150 dpi, /printer and
    /// /prepress keep 300 dpi (prepress also keeps colour fidelity).
    var pdfSettings: String {
        switch self { case .smaller: "/ebook"; case .balanced: "/printer"; case .best: "/prepress" }
    }
}

// MARK: - Results

struct CompressionFailure: LocalizedError, Sendable, Equatable {
    enum Reason: String, Sendable, Equatable, CaseIterable {
        case missingTool
        case permissionDenied
        case emptyOrUnreadable
        case toolError
        case destinationInsideSource
        case cancelled
        case other

        var label: String {
            switch self {
            case .missingTool: "Missing tool"
            case .permissionDenied: "Permission denied"
            case .emptyOrUnreadable: "Empty or unreadable file"
            case .toolError: "Tool error"
            case .destinationInsideSource: "Destination inside source folder"
            case .cancelled: "Cancelled"
            case .other: "Error"
            }
        }
    }

    let reason: Reason
    let message: String
    let suggestion: String
    /// Complete raw tool stderr (with temporary staging paths replaced by the file name),
    /// kept for Copy details while `message` stays concise for the row.
    let toolOutput: String?

    init(reason: Reason, message: String, suggestion: String, toolOutput: String? = nil) {
        self.reason = reason
        self.message = message
        self.suggestion = suggestion
        self.toolOutput = toolOutput
    }

    var errorDescription: String? { message }

    /// Condenses raw tool stderr for the row by dropping help-pointer lines
    /// (containing "--help") and keeping at most the last two meaningful lines.
    static func summarizeToolOutput(_ raw: String) -> String {
        raw.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.localizedCaseInsensitiveContains("--help") }
            .suffix(2)
            .joined(separator: " | ")
    }

    func formattedDetails(fileName: String) -> String {
        var lines = [
            "File: \(fileName)",
            "Reason: \(reason.label)",
            "Message: \(message)",
            "Suggested fix: \(suggestion)",
        ]
        if let toolOutput, !toolOutput.isEmpty {
            lines.append("Tool output:\n\(toolOutput)")
        }
        return lines.joined(separator: "\n")
    }

    static func classify(_ error: Error, destination: URL) -> CompressionFailure {
        if let failure = error as? CompressionFailure {
            return failure
        }
        if error is CancellationError {
            return CompressionFailure(
                reason: .cancelled,
                message: "Cancelled",
                suggestion: "Run Compress again if you still want to compress this file."
            )
        }
        let ns = error as NSError
        let blocked = ns.domain == NSCocoaErrorDomain && [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(ns.code)
            || ns.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(ns.code)
        if blocked {
            return CompressionFailure(
                reason: .permissionDenied,
                message: "macOS blocked access to \(destination.path). Allow Vehla under System Settings → Privacy & Security → Files & Folders.",
                suggestion: "Open System Settings → Privacy & Security → Files & Folders and allow Vehla, or choose a different destination folder."
            )
        }
        let unreadable = ns.domain == NSCocoaErrorDomain && [
            NSFileNoSuchFileError,
            NSFileReadNoSuchFileError,
            NSFileReadCorruptFileError,
            NSFileReadUnknownError,
        ].contains(ns.code)
            || ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT)
        if unreadable {
            return CompressionFailure(
                reason: .emptyOrUnreadable,
                message: error.localizedDescription,
                suggestion: "Make sure the file still exists, opens normally, and isn't damaged."
            )
        }
        return CompressionFailure(
            reason: .other,
            message: error.localizedDescription,
            suggestion: "Try compressing the file again or choose a different destination folder."
        )
    }
}

struct CompressionResult: Sendable, Equatable {
    enum Status: Sendable, Equatable {
        case compressed, alreadyOptimal, alreadyCompressed, failed
    }

    struct FileFailure: Sendable, Equatable {
        let relativePath: String
        let failure: CompressionFailure
    }

    var status: Status
    var before: Int64 = 0
    var after: Int64 = 0
    var outputName: String?
    var message: String?
    var failure: CompressionFailure?
    /// For folders compressed file by file: how many files were in it, how many failed,
    /// and the per-file failure details (path relative to the folder).
    var fileCount = 1
    var failedCount = 0
    var fileFailures: [FileFailure] = []
    /// What happened to the original when "move originals to Trash" is on.
    var trashNote: String?
    var movedToTrash = false

    var isCancelled: Bool { failure?.reason == .cancelled }
    var isFailure: Bool { status == .failed && !isCancelled }
    var totalFailedCount: Int { isFailure ? max(1, failedCount) : failedCount }

    var savedBytes: Int64 { status == .compressed ? before - after : 0 }

    var savedFraction: Double {
        guard status == .compressed, before > 0 else { return 0 }
        return 1 - Double(after) / Double(before)
    }

    static let maxDisplayedFileFailures = 3

    static func previewFileFailures(
        _ failures: [FileFailure],
        limit: Int = maxDisplayedFileFailures
    ) -> (shown: [FileFailure], overflowNote: String?) {
        let sorted = failures.sorted {
            $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
        guard sorted.count > limit else { return (sorted, nil) }
        let remaining = sorted.count - limit
        return (Array(sorted.prefix(limit)), "and \(remaining) more — use Copy details for the full list")
    }

    mutating func fail(_ failure: CompressionFailure) {
        status = .failed
        self.failure = failure
        message = failure.message
    }
}

// MARK: - Running tools

struct ProcessOutput: Sendable {
    var status: Int32
    var stdout: String
    var stderr: String
}

private final class LockedText: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    func append(_ text: String) { lock.lock(); value += text; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return value }
}

private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = ""
    func feed(_ text: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        pending += text
        var lines = pending.components(separatedBy: "\n")
        pending = lines.removeLast()
        return lines
    }
}

private final class ProcessBox: @unchecked Sendable {
    let process = Process()
}

enum Tools {
    static let searchDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    static func find(_ name: String) -> String? {
        searchDirectories
            .map { "\($0)/\(name)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func require(
        _ name: String,
        displayName: String? = nil,
        affects: String,
        hint: String,
        finder: (String) -> String? = Tools.find
    ) throws -> String {
        guard let path = finder(name) else {
            let label = displayName ?? name
            throw CompressionFailure(
                reason: .missingTool,
                message: "\(label) isn't installed, so \(affects) can't be compressed.",
                suggestion: hint
            )
        }
        return path
    }
}

/// Runs a tool without a shell. Cancelling the surrounding task terminates it.
func runProcess(
    _ executable: String,
    _ arguments: [String],
    currentDirectory: URL? = nil,
    onStdoutLine: (@Sendable (String) -> Void)? = nil
) async -> ProcessOutput {
    let box = ProcessBox()
    let process = box.process
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = currentDirectory

    let outPipe = Pipe()
    let errPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = errPipe
    process.standardInput = FileHandle.nullDevice

    let outText = LockedText()
    let errText = LockedText()
    let splitter = LineSplitter()

    outPipe.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
        outText.append(text)
        if let onStdoutLine { splitter.feed(text).forEach(onStdoutLine) }
    }
    errPipe.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        if !data.isEmpty, let text = String(data: data, encoding: .utf8) { errText.append(text) }
    }

    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                if let rest = try? outPipe.fileHandleForReading.readToEnd(),
                   let text = String(data: rest, encoding: .utf8) { outText.append(text) }
                if let rest = try? errPipe.fileHandleForReading.readToEnd(),
                   let text = String(data: rest, encoding: .utf8) { errText.append(text) }
                continuation.resume(returning: ProcessOutput(
                    status: finished.terminationStatus,
                    stdout: outText.text,
                    stderr: errText.text
                ))
            }
            do {
                try process.run()
            } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: ProcessOutput(
                    status: -1, stdout: "", stderr: error.localizedDescription
                ))
            }
        }
    } onCancel: {
        if box.process.isRunning { box.process.terminate() }
    }
}

// MARK: - Engine

struct CompressionEngine: Sendable {
    let destination: URL
    var quality: QualityPreset = .balanced
    /// Use the Mac's hardware video encoder: much faster, somewhat larger files.
    var fastVideo = false
    /// Move the original to the Trash once its compressed version and a
    /// verified copy are safely in the destination.
    var trashOriginal = false
    /// Overridable for tests.
    var hardwareEncoder = "hevc_videotoolbox"
    var toolFinder: @Sendable (String) -> String? = Tools.find
    var movePartial: @Sendable (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    var trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    /// A result must be at least this much smaller than the original to be kept.
    static let minimumSaving = 0.97

    /// Audio that is safe to copy untouched: no quality loss, and the only
    /// option for codecs ffmpeg cannot decode, such as the iPhone's spatial
    /// "apple_apac".
    static let copyableAudio: Set<String> = ["aac", "apple_apac", "alac", "ac3", "eac3", "mp3"]

    private struct Plan {
        var outputName: String
        var executable: String
        var arguments: @Sendable (_ input: URL, _ output: URL) -> [String]
        var isZip = false
    }

    /// Compresses one item and saves a copy of the original beside the result.
    func compress(
        _ source: URL,
        isDirectory: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> CompressionResult {
        var result = CompressionResult(status: .failed)
        let fm = FileManager.default
        let kind = MediaKind.classify(source, isDirectory: isDirectory)

        do {
            guard fm.fileExists(atPath: source.path) else {
                throw CompressionFailure(
                    reason: .emptyOrUnreadable,
                    message: "This file could not be found. It may have been moved or deleted.",
                    suggestion: "Make sure the file still exists and add it again."
                )
            }
            result.before = Self.size(of: source)

            if isDirectory, Self.isInside(destination, source) {
                throw CompressionFailure(
                    reason: .destinationInsideSource,
                    message: "The destination folder is inside the folder being compressed.",
                    suggestion: "Choose a destination folder outside the folder you are compressing."
                )
            }
            // A dropped file that the sending app never finished handing over
            // arrives empty. There is nothing to compress, and copying it would
            // put an empty "original" in the destination.
            if !isDirectory, result.before == 0 {
                throw CompressionFailure(
                    reason: .emptyOrUnreadable,
                    message: "This file is empty (0 bytes), so there's nothing to compress. If you dragged it in from another app such as Photos, add it again.",
                    suggestion: "Check that the original file isn't empty, or drag it in again from the source app."
                )
            }
            if kind == .skip {
                _ = try copyOriginal(source)
                result.status = .alreadyCompressed
                result.after = result.before
                result.message = "Already compressed. Only the original was saved."
                return result
            }

            // Helper tools work on a private copy in the temp folder, so only
            // this process touches the user's folders.
            let stage = fm.temporaryDirectory
                .appendingPathComponent("vehla-compressor-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stage) }

            let stagedIn = stage.appendingPathComponent(source.lastPathComponent)
            try fm.copyItem(at: source, to: stagedIn)
            try Task.checkCancellation()

            var plan = try await makePlan(kind, source: source, stagedIn: stagedIn, hardware: fastVideo)
            let finalURL = Self.uniqueURL(in: destination, name: plan.outputName)
            let stagedOut = stage.appendingPathComponent("result.\(finalURL.pathExtension)")

            var output: ProcessOutput
            if plan.isZip {
                let target = isDirectory ? "./\(stagedIn.lastPathComponent)" : stagedIn.path
                let flags = isDirectory ? ["-9", "-q", "-r", "-X"] : ["-9", "-q", "-X", "-j"]
                output = await runProcess(plan.executable, flags + [stagedOut.path, target], currentDirectory: stage)
            } else {
                var duration: Double?
                if kind == .video { duration = await Self.videoDuration(stagedIn, finder: toolFinder) }
                let parser = kind == .video ? Self.progressParser(duration: duration, progress) : nil
                output = await runProcess(plan.executable, plan.arguments(stagedIn, stagedOut), onStdoutLine: parser)
                // If the hardware encoder can't handle this video, fall back to the standard one.
                if output.status != 0, kind == .video, fastVideo, !Task.isCancelled {
                    try? fm.removeItem(at: stagedOut)
                    progress(0)
                    plan = try await makePlan(kind, source: source, stagedIn: stagedIn, hardware: false)
                    output = await runProcess(plan.executable, plan.arguments(stagedIn, stagedOut), onStdoutLine: parser)
                    result.message = "The hardware encoder couldn't handle this video, so the standard encoder was used."
                }
            }
            try Task.checkCancellation()

            let tool = URL(fileURLWithPath: plan.executable).lastPathComponent
            // Tool messages name files by their staging path; show the file's own name instead.
            let rawOutput = output.stderr
                .replacingOccurrences(of: stagedIn.path, with: source.lastPathComponent)
                .replacingOccurrences(of: stage.path + "/", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = CompressionFailure.summarizeToolOutput(rawOutput)
            let savedRawOutput = rawOutput.isEmpty ? nil : rawOutput
            guard output.status == 0 else {
                throw CompressionFailure(
                    reason: .toolError,
                    message: "\(tool) failed: \(detail.isEmpty ? "exit \(output.status)" : detail)",
                    suggestion: "Make sure the file opens normally and isn't damaged, or try a different quality preset.",
                    toolOutput: savedRawOutput
                )
            }
            // Some tools (sips) report success after skipping a file they can't
            // read. No output means failure, whatever the exit status says.
            guard fm.fileExists(atPath: stagedOut.path), Self.size(of: stagedOut) > 0 else {
                throw CompressionFailure(
                    reason: .emptyOrUnreadable,
                    message: "\(tool) couldn't read this file\(detail.isEmpty ? "." : ": \(detail)")",
                    suggestion: "Make sure the file opens normally and isn't damaged or an unsupported package.",
                    toolOutput: savedRawOutput
                )
            }

            let after = Self.size(of: stagedOut)
            // The tools worked on the snapshot taken at the start. If the file
            // changed meanwhile (still downloading, syncing or recording), the
            // compressed output is stale: say so, and never trash on its strength.
            let changedDuringCompression = !FileManager.default.contentsEqual(atPath: source.path, andPath: stagedIn.path)
            if changedDuringCompression {
                result.message = "The file changed while it was being compressed, so the compressed copy is from before the change."
            }
            let originalCopy = try copyOriginal(source)

            if Double(after) < Double(result.before) * Self.minimumSaving {
                let partial = destination.appendingPathComponent(".\(finalURL.lastPathComponent).partial")
                do {
                    try fm.copyItem(at: stagedOut, to: partial)
                    try movePartial(partial, finalURL)
                } catch {
                    try? fm.removeItem(at: partial)
                    // Only remove the exact copy created by copyOriginal in this call;
                    // never touch the user's original source file.
                    if let originalCopy, Self.resolvedPath(originalCopy) != Self.resolvedPath(source) {
                        try? fm.removeItem(at: originalCopy)
                    }
                    throw error
                }
                result.status = .compressed
                result.after = after
                result.outputName = finalURL.lastPathComponent
                if trashOriginal {
                    // Removing the row mid-batch must not reach this step.
                    try Task.checkCancellation()
                    moveOriginalToTrash(source, copy: originalCopy, changed: changedDuringCompression, into: &result)
                }
            } else {
                result.status = .alreadyOptimal
                result.after = result.before
                result.message = "Already well optimised. Only the original was saved."
            }
            progress(1)
            return result
        } catch is CancellationError {
            result.fail(CompressionFailure.classify(CancellationError(), destination: destination))
            return result
        } catch {
            result.fail(CompressionFailure.classify(error, destination: destination))
            return result
        }
    }

    // MARK: Plans

    private func makePlan(_ kind: MediaKind, source: URL, stagedIn: URL, hardware: Bool = false) async throws -> Plan {
        let stem = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        let name = "\(stem)-compressed.\(ext)"
        let q = quality

        switch kind {
        case .jpeg:
            return Plan(outputName: name, executable: "/usr/bin/sips") {
                ["-s", "format", "jpeg", "-s", "formatOptions", "\(q.jpegQuality)", $0.path, "--out", $1.path]
            }
        case .heic:
            return Plan(outputName: name, executable: "/usr/bin/sips") {
                ["-s", "format", "heic", "-s", "formatOptions", "\(q.heicQuality)", $0.path, "--out", $1.path]
            }
        case .webp:
            let cwebp = try Tools.require("cwebp", affects: "WebP images",
                                          hint: "Install it with: brew install webp", finder: toolFinder)
            return Plan(outputName: name, executable: cwebp) {
                ["-q", "\(q.webpQuality)", "-m", "6", "-metadata", "none", $0.path, "-o", $1.path]
            }
        case .png:
            if let oxipng = toolFinder("oxipng") {
                return Plan(outputName: name, executable: oxipng) {
                    ["-o", "4", "--strip", "safe", "--out", $1.path, $0.path]
                }
            }
            let ffmpeg = try Tools.require("ffmpeg", affects: "PNG files",
                                           hint: "Install it with: brew install ffmpeg", finder: toolFinder)
            return Plan(outputName: name, executable: ffmpeg) {
                ["-v", "error", "-y", "-i", $0.path, "-c:v", "png", "-compression_level", "9", "-pred", "mixed", $1.path]
            }
        case .pdf:
            let gs = try Tools.require("gs", displayName: "Ghostscript (gs)", affects: "PDFs",
                                       hint: "Install it with: brew install ghostscript", finder: toolFinder)
            return Plan(outputName: name, executable: gs) {
                ["-sDEVICE=pdfwrite", "-dCompatibilityLevel=1.6", "-dPDFSETTINGS=\(q.pdfSettings)",
                 "-dDetectDuplicateImages=true", "-dCompressFonts=true",
                 "-dNOPAUSE", "-dQUIET", "-dBATCH", "-sOutputFile=\($1.path)", $0.path]
            }
        case .video:
            let ffmpeg = try Tools.require("ffmpeg", affects: "videos",
                                           hint: "Install it with: brew install ffmpeg", finder: toolFinder)
            let codecs = await Self.audioCodecs(stagedIn, finder: toolFinder)
            let copyAudio = !codecs.isEmpty && codecs.allSatisfy(Self.copyableAudio.contains)
            let container = codecs.contains("apple_apac") ? "mov" : "mp4" // APAC only lives in QuickTime
            let encoder = hardware
                ? ["-c:v", hardwareEncoder, "-q:v", "\(q.hardwareVideoQuality)"]
                : ["-c:v", "libx265", "-crf", "\(q.videoCRF)", "-preset", "medium"]
            return Plan(outputName: "\(stem)-compressed.\(container)", executable: ffmpeg) {
                ["-v", "error", "-y", "-progress", "pipe:1", "-nostats", "-i", $0.path,
                 "-map", "0:v:0", "-map", "0:a?", "-sn", "-dn"]
                + encoder + ["-tag:v", "hvc1"]
                + (copyAudio ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "160k"])
                + ["-movflags", "+faststart", $1.path]
            }
        case .generic, .skip:
            return Plan(
                outputName: "\(source.lastPathComponent).zip",
                executable: "/usr/bin/zip",
                arguments: { _, _ in [] },
                isZip: true
            )
        }
    }

    private static func audioCodecs(_ url: URL, finder: (String) -> String? = Tools.find) async -> [String] {
        guard let ffprobe = finder("ffprobe") else { return [] }
        let out = await runProcess(ffprobe, ["-v", "error", "-select_streams", "a",
                                             "-show_entries", "stream=codec_name", "-of", "csv=p=0", url.path])
        return out.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func videoDuration(_ url: URL, finder: (String) -> String? = Tools.find) async -> Double? {
        guard let ffprobe = finder("ffprobe") else { return nil }
        let out = await runProcess(ffprobe, ["-v", "error", "-show_entries", "format=duration",
                                             "-of", "csv=p=0", url.path])
        return Double(out.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func progressParser(
        duration: Double?,
        _ progress: @escaping @Sendable (Double) -> Void
    ) -> @Sendable (String) -> Void {
        { line in
            guard let duration, duration > 0, line.hasPrefix("out_time_us="),
                  let micros = Double(line.dropFirst("out_time_us=".count)) else { return }
            progress(min(0.99, max(0, micros / 1_000_000 / duration)))
        }
    }

    // MARK: Files

    /// Saves a copy of the original in the destination and returns where it
    /// went, or nil when the original already lives in the destination.
    private func copyOriginal(_ source: URL) throws -> URL? {
        let parent = Self.resolvedPath(source.deletingLastPathComponent())
        if parent == Self.resolvedPath(destination) { return nil } // already there
        let target = Self.uniqueURL(in: destination, name: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    /// Trashes the original only when a byte-for-byte identical copy exists in
    /// the destination. The Trash keeps it recoverable.
    private func moveOriginalToTrash(_ source: URL, copy: URL?, changed: Bool, into result: inout CompressionResult) {
        guard let copy else {
            result.trashNote = "Original kept: it is already in the destination folder."
            return
        }
        guard !changed else {
            result.trashNote = "Original kept: it changed while it was being compressed."
            return
        }
        guard FileManager.default.contentsEqual(atPath: source.path, andPath: copy.path) else {
            result.trashNote = "Original kept: its copy in the destination couldn't be verified."
            return
        }
        do {
            try trash(source)
            result.movedToTrash = true
            result.trashNote = "Original moved to the Trash."
        } catch {
            result.trashNote = "Original kept: \(error.localizedDescription)"
        }
    }

    /// Names handed out during this run, so files compressed in parallel never
    /// pick the same output name before either has been written.
    private static let reserved = NameReservations()

    static func resetNameReservations() { reserved.reset() }

    /// "photo.jpg" -> "photo (1).jpg" when the name is taken.
    static func uniqueURL(in directory: URL, name: String) -> URL {
        reserved.claim { taken in
            let fm = FileManager.default
            func free(_ url: URL) -> Bool { !fm.fileExists(atPath: url.path) && !taken.contains(url.standardizedFileURL.path) }
            var candidate = directory.appendingPathComponent(name)
            guard !free(candidate) else { return candidate }
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            var n = 1
            repeat {
                candidate = directory.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
                n += 1
            } while !free(candidate)
            return candidate
        }
    }

    static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
        var total: Int64 = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        if let walker = fm.enumerator(at: url, includingPropertiesForKeys: keys) {
            for case let child as URL in walker {
                let values = try? child.resourceValues(forKeys: Set(keys))
                if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
            }
        }
        return total
    }

    static func isInside(_ child: URL, _ parent: URL) -> Bool {
        let c = resolvedPath(child), p = resolvedPath(parent)
        return c == p || c.hasPrefix(p == "/" ? "/" : p + "/")
    }

    /// The real location of `url`, with symbolic links resolved, so two paths
    /// to the same folder compare equal. The deepest part of the path that
    /// exists is resolved with realpath(3), then any parts that don't exist yet
    /// (such as mirror folders about to be created) are added back unchanged.
    /// Foundation's resolvingSymlinksInPath() isn't used: it leaves a path that
    /// doesn't exist completely unresolved, so an existing folder and a
    /// not-yet-created folder inside it would stop comparing as nested.
    static func resolvedPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while true {
            if let real = realpath(existing.path, nil) {
                defer { free(real) }
                var path = String(cString: real)
                for name in missing.reversed() {
                    path += path.hasSuffix("/") ? name : "/" + name
                }
                return path
            }
            let up = existing.deletingLastPathComponent().standardizedFileURL
            if up.path == existing.path { return url.standardizedFileURL.path }
            missing.append(existing.lastPathComponent)
            existing = up
        }
    }
}

final class NameReservations: @unchecked Sendable {
    private let lock = NSLock()
    private var taken: Set<String> = []

    func claim(_ pick: (Set<String>) -> URL) -> URL {
        lock.lock(); defer { lock.unlock() }
        let url = pick(taken)
        taken.insert(url.standardizedFileURL.path)
        return url
    }

    func reset() {
        lock.lock(); taken.removeAll(); lock.unlock()
    }
}

// MARK: - Free space

enum Preflight {
    /// Each file is staged in the temp folder (its size, plus the result) and
    /// then saved to the destination beside a copy of the original, so a batch
    /// needs about twice its size in the destination and twice its largest
    /// file in temp. Returns a message when there isn't room, else nil.
    static func check(sizes: [Int64], destination: URL, temporary: URL = FileManager.default.temporaryDirectory) -> String? {
        check(destinationBytes: sizes.reduce(0, +), stagingSizes: sizes, parallel: 1,
              destination: destination, temporary: temporary)
    }

    /// `stagingSizes` are the amounts copied into temp at once per job (a
    /// folder compressed file by file only stages its largest file);
    /// `parallel` jobs can be staged at the same time.
    static func check(
        destinationBytes: Int64,
        stagingSizes: [Int64],
        parallel: Int,
        destination: URL,
        temporary: URL = FileManager.default.temporaryDirectory
    ) -> String? {
        guard !stagingSizes.isEmpty else { return nil }
        let margin = 1.05
        let destinationNeeded = Int64(Double(destinationBytes) * 2 * margin)
        let concurrent = stagingSizes.sorted(by: >).prefix(max(1, parallel)).reduce(0, +)
        let temporaryNeeded = Int64(Double(concurrent) * 2 * margin)

        func available(_ url: URL) -> (free: Int64, volume: URL?)? {
            let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeURLKey]
            guard let values = try? url.resourceValues(forKeys: keys),
                  let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
            return (free, values.volume)
        }
        guard let dest = available(destination), let temp = available(temporary) else { return nil }

        if let a = dest.volume, let b = temp.volume, a == b {
            let needed = destinationNeeded + temporaryNeeded
            return dest.free >= needed ? nil
                : "Not enough free space: this batch needs about \(Format.bytes(needed)) and the disk has \(Format.bytes(dest.free))."
        }
        if dest.free < destinationNeeded {
            return "Not enough room in the destination folder: it needs about \(Format.bytes(destinationNeeded)) and has \(Format.bytes(dest.free))."
        }
        if temp.free < temporaryNeeded {
            return "Not enough free space on your startup disk for working files: needs about \(Format.bytes(temporaryNeeded)) and has \(Format.bytes(temp.free))."
        }
        return nil
    }
}

// MARK: - Formatting

enum Format {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}

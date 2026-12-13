import AppKit
import os
import VehlaNativeUISDK
import XCTest
@testable import CompressorWorkspace

/// Typed failures, failure cleanup, and folder-expansion safety (Stage 1).
final class ErrorHandlingTests: XCTestCase {
    private var work: URL!
    private var input: URL!
    private var output: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory
            .appendingPathComponent("errors-\(UUID().uuidString)", isDirectory: true)
        input = work.appendingPathComponent("in", isDirectory: true)
        output = work.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        CompressionEngine.resetNameReservations()
    }

    override func tearDownWithError() throws {
        // Restore writable permissions on any read-only test folders before deleting.
        if let enumerator = FileManager.default.enumerator(at: work, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: work.path)
        try? FileManager.default.removeItem(at: work)
    }

    private func compressibleText(at url: URL) throws -> Data {
        let data = Data(String(repeating: "compress me please ", count: 40_000).utf8)
        try data.write(to: url)
        return data
    }

    private func stagingCount() throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("vehla-compressor-") }
            .count
    }

    // MARK: Typed failures

    func testMissingToolProducesTypedFailure() async throws {
        let pdf = input.appendingPathComponent("doc.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: pdf)

        let engine = CompressionEngine(destination: output, toolFinder: { _ in nil })
        let result = await engine.compress(pdf, isDirectory: false) { _ in }

        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(result.isFailure)
        XCTAssertFalse(result.isCancelled)
        let failure = try XCTUnwrap(result.failure)
        XCTAssertEqual(failure.reason, .missingTool)
        XCTAssertEqual(failure.message, "Ghostscript (gs) isn't installed, so PDFs can't be compressed.")
        XCTAssertEqual(failure.suggestion, "Install it with: brew install ghostscript")
        XCTAssertFalse(failure.message.contains("brew install"), "install command belongs only in suggestion")
        XCTAssertEqual(result.message, failure.message)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [])
    }

    func testPermissionDeniedProducesTypedFailure() async throws {
        let file = input.appendingPathComponent("notes.txt")
        let originalData = try compressibleText(at: file)
        let locked = work.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let engine = CompressionEngine(destination: locked, trashOriginal: true, trash: { _ in
            XCTFail("failed file must never be trashed")
        })
        let result = await engine.compress(file, isDirectory: false) { _ in }

        XCTAssertEqual(result.status, .failed)
        let failure = try XCTUnwrap(result.failure)
        XCTAssertEqual(failure.reason, .permissionDenied)
        XCTAssertTrue(failure.message.contains("Files & Folders"), failure.message)
        XCTAssertTrue(failure.suggestion.contains("Files & Folders"), failure.suggestion)
        XCTAssertEqual(try Data(contentsOf: file), originalData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: locked.path), [])
    }

    func testEmptyAndMissingFilesProduceEmptyOrUnreadableReason() async throws {
        let empty = input.appendingPathComponent("empty.jpg")
        FileManager.default.createFile(atPath: empty.path, contents: Data())
        let emptyResult = await CompressionEngine(destination: output).compress(empty, isDirectory: false) { _ in }
        XCTAssertEqual(emptyResult.failure?.reason, .emptyOrUnreadable)
        XCTAssertTrue(emptyResult.message?.contains("empty (0 bytes)") ?? false)

        let missing = input.appendingPathComponent("gone.jpg")
        let missingResult = await CompressionEngine(destination: output).compress(missing, isDirectory: false) { _ in }
        XCTAssertEqual(missingResult.failure?.reason, .emptyOrUnreadable)
        XCTAssertFalse(missingResult.failure?.suggestion.isEmpty ?? true)
    }

    func testCorruptFileProducesToolErrorAndLeavesDestinationClean() async throws {
        let corrupt = input.appendingPathComponent("broken.jpeg")
        let bytes = Data((0..<4096).map { UInt8($0 & 0xFF) })
        try bytes.write(to: corrupt)
        let stagingBefore = try stagingCount()

        let engine = CompressionEngine(destination: output, trashOriginal: true, trash: { _ in
            XCTFail("failed file must never be trashed")
        })
        let result = await engine.compress(corrupt, isDirectory: false) { _ in }

        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.failure?.reason, .toolError)
        XCTAssertTrue(result.message?.hasPrefix("sips failed") ?? false, result.message ?? "nil")
        XCTAssertFalse(result.message?.contains("--help") ?? true, "row message should drop --help lines: \(result.message ?? "")")
        XCTAssertEqual(try Data(contentsOf: corrupt), bytes, "original untouched")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [])
        XCTAssertEqual(try stagingCount(), stagingBefore)
    }

    func testToolErrorDropsHelpLinesInRowAndKeepsRawOutputInCopyDetails() async throws {
        let sampleRaw = """
            Warning: ignored header line
            Error: Cannot extract image from file.
            Error 13: an unknown error occurred
            Try 'sips --help' for help using this tool
            """
        let summary = CompressionFailure.summarizeToolOutput(sampleRaw)
        XCTAssertEqual(summary, "Error: Cannot extract image from file. | Error 13: an unknown error occurred")
        XCTAssertFalse(summary.contains("--help"))

        // End-to-end corrupt JPEG through sips: row message drops --help, Copy details keeps raw tool output.
        let corrupt = input.appendingPathComponent("broken.jpeg")
        try Data((0..<4096).map { UInt8($0 & 0xFF) }).write(to: corrupt)
        let result = await CompressionEngine(destination: output).compress(corrupt, isDirectory: false) { _ in }
        let failure = try XCTUnwrap(result.failure)
        XCTAssertEqual(failure.reason, .toolError)
        XCTAssertFalse(failure.message.contains("--help"), failure.message)
        let raw = try XCTUnwrap(failure.toolOutput)
        XCTAssertTrue(raw.contains("--help"), "raw sips output should be preserved for Copy details: \(raw)")
        XCTAssertFalse(raw.contains("/var/folders"), "staging path should still be sanitized in raw output")

        let details = failure.formattedDetails(fileName: "broken.jpeg")
        XCTAssertTrue(details.contains("Tool output:\n\(raw)"), details)
    }

    func testDestinationInsideSourceProducesTypedFailure() async throws {
        let folder = input.appendingPathComponent("Album", isDirectory: true)
        let inner = folder.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)

        let engineResult = await CompressionEngine(destination: inner).compress(folder, isDirectory: true) { _ in }
        XCTAssertEqual(engineResult.status, .failed)
        XCTAssertEqual(engineResult.failure?.reason, .destinationInsideSource)

        XCTAssertThrowsError(try FolderExpansion.units(for: folder, owner: UUID(), into: inner)) { error in
            let failure = error as? CompressionFailure
            XCTAssertEqual(failure?.reason, .destinationInsideSource)
        }
    }

    func testCancelledCompressionUsesTypedReasonNotJustText() async throws {
        let file = input.appendingPathComponent("notes.txt")
        _ = try compressibleText(at: file)

        let destination = output!
        let task = Task {
            // Cancel before compress starts so Task.checkCancellation triggers deterministically.
            await CompressionEngine(destination: destination).compress(file, isDirectory: false) { _ in }
        }
        task.cancel()
        let result = await task.value

        XCTAssertEqual(result.failure?.reason, .cancelled)
        XCTAssertTrue(result.isCancelled)
        XCTAssertFalse(result.isFailure)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [])
    }

    func testClassifyOtherErrorAndFormattedDetails() {
        let arbitrary = NSError(domain: "com.example.test", code: 42, userInfo: [
            NSLocalizedDescriptionKey: "Disk I/O glitch",
        ])
        let failure = CompressionFailure.classify(arbitrary, destination: output)
        XCTAssertEqual(failure.reason, .other)
        XCTAssertEqual(failure.message, "Disk I/O glitch")
        XCTAssertFalse(failure.suggestion.isEmpty)

        let text = failure.formattedDetails(fileName: "clip.mov")
        XCTAssertTrue(text.contains("File: clip.mov"))
        XCTAssertTrue(text.contains("Reason: Error"))
        XCTAssertTrue(text.contains("Message: Disk I/O glitch"))
        XCTAssertTrue(text.contains("Suggested fix: \(failure.suggestion)"))
    }

    // MARK: Cleanup hardening (Amendments 1 & 2)

    func testFailedMoveRemovesPartialAndOriginalCopyWhenDestinationIsSeparate() async throws {
        let file = input.appendingPathComponent("notes.txt")
        let originalData = try compressibleText(at: file)
        let stagingBefore = try stagingCount()

        let sawPartial = OSAllocatedUnfairLock(initialState: false)
        let engine = CompressionEngine(
            destination: output,
            trashOriginal: true,
            movePartial: { partial, _ in
                let exists = FileManager.default.fileExists(atPath: partial.path)
                sawPartial.withLock { $0 = exists }
                throw CocoaError(.fileWriteOutOfSpace)
            },
            trash: { _ in XCTFail("failed file must never be trashed") }
        )
        let result = await engine.compress(file, isDirectory: false) { _ in }

        XCTAssertTrue(sawPartial.withLock { $0 }, "partial file should exist before movePartial fails")
        XCTAssertEqual(result.status, .failed)
        XCTAssertFalse(result.movedToTrash)
        XCTAssertEqual(try Data(contentsOf: file), originalData, "source original must stay intact")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [],
                       "neither .partial nor the copied original may remain in destination")
        XCTAssertEqual(try stagingCount(), stagingBefore, "staging folder cleaned up")
    }

    func testFailedMoveInSameFolderRemovesPartialOnlyAndNeverTouchesOriginal() async throws {
        // Amendment 1: when destination is the source's own folder, copyOriginal returns nil.
        // Failure cleanup must remove .partial and MUST NOT remove or touch the source file.
        let file = input.appendingPathComponent("notes.txt")
        let originalData = try compressibleText(at: file)
        let stagingBefore = try stagingCount()

        let sawPartial = OSAllocatedUnfairLock(initialState: false)
        let engine = CompressionEngine(
            destination: input,
            trashOriginal: true,
            movePartial: { partial, _ in
                let exists = FileManager.default.fileExists(atPath: partial.path)
                sawPartial.withLock { $0 = exists }
                throw CocoaError(.fileWriteOutOfSpace)
            },
            trash: { _ in XCTFail("failed file must never be trashed") }
        )
        let result = await engine.compress(file, isDirectory: false) { _ in }

        XCTAssertTrue(sawPartial.withLock { $0 }, "partial file should exist before movePartial fails")
        XCTAssertEqual(result.status, .failed)
        XCTAssertFalse(result.movedToTrash)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "source file MUST survive same-folder failure")
        XCTAssertEqual(try Data(contentsOf: file), originalData, "source file contents must be untouched")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: input.path), ["notes.txt"],
                       "only the untouched original may remain; no .partial or compressed output")
        XCTAssertEqual(try stagingCount(), stagingBefore)
    }

    func testReadOnlySameFolderFailsCleanlyAndLeavesOriginalUntouched() async throws {
        let folder = work.appendingPathComponent("same-locked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("notes.txt")
        let originalData = try compressibleText(at: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        let engine = CompressionEngine(destination: folder, trashOriginal: true, trash: { _ in
            XCTFail("failed file must never be trashed")
        })
        let result = await engine.compress(file, isDirectory: false) { _ in }

        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.failure?.reason, .permissionDenied)
        XCTAssertEqual(try Data(contentsOf: file), originalData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["notes.txt"])
    }

    func testFolderExpansionRemovesEmptyMirrorRootOnFailure() throws {
        // Amendment 2: root created in this call and still empty -> removed via rmdir.
        let folder = input.appendingPathComponent("Album", isDirectory: true)
        let sub = folder.appendingPathComponent("Day 1", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        _ = try compressibleText(at: sub.appendingPathComponent("a.txt"))

        XCTAssertThrowsError(
            try FolderExpansion.units(for: folder, owner: UUID(), into: output) { _ in
                throw CocoaError(.fileWriteNoPermission)
            }
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [],
                       "empty mirror root created in this call should be removed")
    }

    func testFolderExpansionRemovesCreatedSubfoldersDeepestFirstOnFailure() throws {
        // Addition 2: failure after creating nested empty subfolders leaves no empty folders behind.
        let folder = input.appendingPathComponent("Album", isDirectory: true)
        let sub1 = folder.appendingPathComponent("Sub1/Nested", isDirectory: true)
        let sub2 = folder.appendingPathComponent("Sub2", isDirectory: true)
        try FileManager.default.createDirectory(at: sub1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sub2, withIntermediateDirectories: true)
        _ = try compressibleText(at: sub1.appendingPathComponent("a.txt"))
        _ = try compressibleText(at: sub2.appendingPathComponent("b.txt"))

        var created = 0
        XCTAssertThrowsError(
            try FolderExpansion.units(for: folder, owner: UUID(), into: output) { target in
                if created == 0 {
                    created += 1
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                } else {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [],
                       "empty subfolders and mirror root created in this call should all be removed via rmdir")
    }

    func testFolderExpansionNeverRemovesNonEmptyMirrorRootRecursively() throws {
        // Amendment 2: if a file exists inside a created subfolder, rmdir must NOT remove it recursively.
        let folder = input.appendingPathComponent("Album", isDirectory: true)
        let sub1 = folder.appendingPathComponent("Sub1", isDirectory: true)
        let sub2 = folder.appendingPathComponent("Sub2", isDirectory: true)
        try FileManager.default.createDirectory(at: sub1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sub2, withIntermediateDirectories: true)
        _ = try compressibleText(at: sub1.appendingPathComponent("a.txt"))
        _ = try compressibleText(at: sub2.appendingPathComponent("b.txt"))

        var created = 0
        var keptFile: URL?
        XCTAssertThrowsError(
            try FolderExpansion.units(for: folder, owner: UUID(), into: output) { target in
                if created == 0 {
                    created += 1
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    let file = target.appendingPathComponent("keep.txt")
                    try Data("precious".utf8).write(to: file)
                    keptFile = file
                } else {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
        )
        let mirrorRoot = output.appendingPathComponent("Album")
        XCTAssertTrue(FileManager.default.fileExists(atPath: mirrorRoot.path),
                      "non-empty mirror root must not be deleted recursively")
        let kept = try XCTUnwrap(keptFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path),
                      "files inside non-empty directories must survive rmdir cleanup")
    }

    func testAggregateIgnoresCancelledAndSynthesisesFailureWhenAllFail() {
        var cancelled = CompressionResult(status: .failed)
        cancelled.fail(CompressionFailure.classify(CancellationError(), destination: output))
        let onlyCancelled = FolderExpansion.aggregate([cancelled], fileCount: 2)
        XCTAssertEqual(onlyCancelled.failedCount, 0, "cancelled jobs must not count as failed")
        XCTAssertNotEqual(onlyCancelled.status, .failed)

        var bad1 = CompressionResult(status: .failed)
        bad1.fail(CompressionFailure(reason: .toolError, message: "sips failed: bad header", suggestion: "Check file."))
        var bad2 = CompressionResult(status: .failed)
        bad2.fail(CompressionFailure(reason: .toolError, message: "sips failed: truncated", suggestion: "Check file."))
        let allFailed = FolderExpansion.aggregate([bad1, bad2], fileCount: 2)
        XCTAssertEqual(allFailed.status, .failed)
        XCTAssertEqual(allFailed.failedCount, 2)
        XCTAssertEqual(allFailed.failure?.reason, .toolError)
        XCTAssertTrue(allFailed.failure?.message.contains("bad header") ?? false)
        XCTAssertTrue(allFailed.failure?.message.contains("truncated") ?? false)
    }
}

// MARK: - Model error handling, retry, details & notifications (Stage 2)

@MainActor
final class ModelErrorHandlingTests: XCTestCase {
    private var work: URL!
    private var data: URL!
    private var output: URL!

    override func setUp() async throws {
        work = FileManager.default.temporaryDirectory
            .appendingPathComponent("model-errors-\(UUID().uuidString)", isDirectory: true)
        data = work.appendingPathComponent("data", isDirectory: true)
        output = work.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["destination": output.path])
            .write(to: data.appendingPathComponent("state.json"))
        CompressionEngine.resetNameReservations()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: work)
    }

    private func makeModel(
        engineToolFinder: @escaping @Sendable (String) -> String? = Tools.find,
        trash: @escaping @Sendable (URL) throws -> Void = { _ in XCTFail("unexpected trash") },
        onAction: @escaping (VehlaWorkspaceAction) -> Void = { _ in }
    ) -> CompressorModel {
        let theme = VehlaWorkspaceTheme(isDark: true, accentColor: .systemBlue, primaryTextColor: .white,
                                        secondaryTextColor: .gray, surfaceColor: .darkGray, backgroundColor: .black)
        let context = VehlaWorkspaceContext(packageID: "x", workspaceID: "compressor", dataDirectory: data,
                                            launchRequest: VehlaWorkspaceLaunchRequest(), theme: theme,
                                            secretLookup: { _ in nil }, actionHandler: onAction)
        let model = CompressorModel(context: context, engineToolFinder: engineToolFinder,
                                    confirmTrash: { true }, trash: trash)
        model.openWhenDone = false
        return model
    }

    private func waitUntilFinished(_ model: CompressorModel) async throws {
        while model.phase == .running {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func makePDF(at url: URL) async throws {
        let gs = try XCTUnwrap(Tools.find("gs"))
        let out = await runProcess(gs, ["-q", "-sDEVICE=pdfwrite", "-dNOPAUSE", "-dBATCH", "-sOutputFile=\(url.path)",
                                        "-c", "/Helvetica findfont 20 scalefont setfont 50 700 moveto (hello) show showpage"])
        XCTAssertEqual(out.status, 0, out.stderr)
    }

    private func makeText(at url: URL) throws {
        try String(repeating: "compress me please ", count: 40_000).write(to: url, atomically: true, encoding: .utf8)
    }

    func testRetryFailedRerunsOnlyFailedRowsWithCurrentSettings() async throws {
        let okFile = work.appendingPathComponent("notes.txt")
        let pdfFile = work.appendingPathComponent("doc.pdf")
        try makeText(at: okFile)
        try await makePDF(at: pdfFile)

        let allowGS = OSAllocatedUnfairLock(initialState: false)
        var notifications: [(title: String, body: String)] = []
        let model = makeModel(
            engineToolFinder: { name in
                if name == "gs", !allowGS.withLock({ $0 }) { return nil }
                return Tools.find(name)
            },
            onAction: { action in
                if case .notify(let title, let body) = action { notifications.append((title, body)) }
            }
        )

        model.addFiles([okFile, pdfFile])
        model.start()
        XCTAssertFalse(model.canRetryFailed, "retry must be unavailable while running")
        try await waitUntilFinished(model)

        XCTAssertEqual(model.failedCount, 1)
        XCTAssertEqual(model.retryableFailedCount, 1)
        XCTAssertTrue(model.canRetryFailed)
        XCTAssertTrue(model.headerSummary?.hasPrefix("Saved ") ?? false, model.headerSummary ?? "nil")
        XCTAssertTrue(model.headerSummary?.hasSuffix("· 1 failed") ?? false, model.headerSummary ?? "nil")
        XCTAssertEqual(notifications.last?.title, "Compressor finished with errors")
        XCTAssertTrue(notifications.last?.body.contains("1 failed") ?? false, notifications.last?.body ?? "nil")

        let filesBeforeRetry = try FileManager.default.contentsOfDirectory(atPath: output.path).sorted()
        XCTAssertEqual(filesBeforeRetry, ["notes.txt", "notes.txt.zip"])

        // Restore gs, change quality preset, and retry only the failed row.
        allowGS.withLock { $0 = true }
        model.setQuality(.smaller)
        model.retryFailed()
        XCTAssertEqual(model.phase, .running)
        XCTAssertFalse(model.canRetryFailed, "retry must be unavailable while retrying")
        try await waitUntilFinished(model)

        XCTAssertEqual(model.failedCount, 0)
        XCTAssertEqual(model.retryableFailedCount, 0)
        XCTAssertFalse(model.canRetryFailed)
        XCTAssertFalse(model.headerSummary?.contains("failed") ?? true, model.headerSummary ?? "nil")

        // Successful row must not have been re-run (no duplicate notes (1).txt.zip).
        let filesAfterRetry = try FileManager.default.contentsOfDirectory(atPath: output.path).sorted()
        XCTAssertFalse(filesAfterRetry.contains { $0.contains("(1)") }, "successful row should not be re-run: \(filesAfterRetry)")
        XCTAssertTrue(filesAfterRetry.contains("doc.pdf"), "retried PDF should now be saved")
    }

    func testPartiallyFailedFolderIsNotRetriedAndCopyDetailsListsEachFailedFile() async throws {
        let folder = work.appendingPathComponent("Album", isDirectory: true)
        let sub = folder.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let good = folder.appendingPathComponent("good.txt")
        let broken = sub.appendingPathComponent("broken.jpeg")
        try makeText(at: good)
        let brokenBytes = Data((0..<4096).map { UInt8($0 & 0xFF) })
        try brokenBytes.write(to: broken)

        let bin = work.appendingPathComponent("FakeTrash", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let trashed = OSAllocatedUnfairLock(initialState: [String]())

        let model = makeModel(trash: { url in
            trashed.withLock { $0.append(url.lastPathComponent) }
            try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)"))
        })
        model.setTrashOriginals(true)
        model.addFiles([folder])
        model.setFolderMode(try XCTUnwrap(model.items.first?.id), .contents)
        model.start()
        try await waitUntilFinished(model)

        let item = try XCTUnwrap(model.items.first)
        guard case .done(let result) = item.state else { return XCTFail("folder not done") }
        XCTAssertEqual(result.status, .compressed)
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertEqual(result.fileFailures.count, 1)
        XCTAssertEqual(result.fileFailures.first?.relativePath, "Sub/broken.jpeg")
        XCTAssertEqual(result.fileFailures.first?.failure.reason, .toolError)

        // Amendment 3: partly-failed folder is NOT retried.
        XCTAssertEqual(model.retryableFailedCount, 0)
        XCTAssertFalse(model.canRetryFailed)
        XCTAssertEqual(model.failedCount, 1)
        XCTAssertTrue(model.headerSummary?.contains("1 failed") ?? false, model.headerSummary ?? "nil")

        // Addition 1: Copy details lists relative path, reason, and message.
        let savedPasteboard = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let savedPasteboard { NSPasteboard.general.setString(savedPasteboard, forType: .string) }
        }
        model.copyErrorDetails(for: item)
        let copied = try XCTUnwrap(NSPasteboard.general.string(forType: .string))
        XCTAssertTrue(copied.contains("Folder: Album"), copied)
        XCTAssertTrue(copied.contains("Sub/broken.jpeg"), copied)
        XCTAssertTrue(copied.contains("Reason: Tool error"), copied)
        XCTAssertTrue(copied.contains("sips failed"), copied)

        // Safety: failed file and its parent folder were never trashed.
        XCTAssertTrue(FileManager.default.fileExists(atPath: broken.path))
        XCTAssertEqual(try Data(contentsOf: broken), brokenBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(trashed.withLock { $0 }.contains("broken.jpeg"))
        XCTAssertFalse(trashed.withLock { $0 }.contains("Album"))
    }

    func testAllFailedFolderCleansEmptyMirrorAndRetriesWithoutDuplicateFolder() async throws {
        let folder = work.appendingPathComponent("Docs", isDirectory: true)
        let sub = folder.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try await makePDF(at: sub.appendingPathComponent("a.pdf"))

        let allowGS = OSAllocatedUnfairLock(initialState: false)
        let model = makeModel(engineToolFinder: { name in
            if name == "gs", !allowGS.withLock({ $0 }) { return nil }
            return Tools.find(name)
        })
        model.addFiles([folder])
        model.setFolderMode(try XCTUnwrap(model.items.first?.id), .contents)
        model.start()
        try await waitUntilFinished(model)

        XCTAssertEqual(model.retryableFailedCount, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [],
                       "empty mirror directories should be cleaned up when every file in the folder fails")

        allowGS.withLock { $0 = true }
        model.retryFailed()
        try await waitUntilFinished(model)

        XCTAssertEqual(model.failedCount, 0)
        let mirrorEntries = try FileManager.default.contentsOfDirectory(atPath: output.path)
        XCTAssertEqual(mirrorEntries, ["Docs"], "retry must not create duplicate 'Docs (1)' mirror folder")
    }

    func testFailedImportedDropIsKeptUntilRetrySucceeds() async throws {
        let allowGS = OSAllocatedUnfairLock(initialState: false)
        let model = makeModel(engineToolFinder: { name in
            if name == "gs", !allowGS.withLock({ $0 }) { return nil }
            return Tools.find(name)
        })

        let imports = DropImporter.importsDirectory(in: data)
        let source = work.appendingPathComponent("dropped.pdf")
        try await makePDF(at: source)
        let received = try DropImporter.copyIntoStorage(source, linkedName: "dropped.pdf",
                                                        suggestedName: nil, type: .pdf, imports: imports).get()
        XCTAssertTrue(received.imported)

        model.addFiles([received.url], imported: true)
        model.start()
        try await waitUntilFinished(model)

        XCTAssertEqual(model.retryableFailedCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: received.url.path),
                      "imported copy must stay on disk after failure so Retry failed can run it")

        allowGS.withLock { $0 = true }
        model.retryFailed()
        try await waitUntilFinished(model)

        XCTAssertEqual(model.failedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: received.url.path),
                       "imported copy should be discarded once retry succeeds")
    }

    func testCopyErrorDetailsForSingleFailedFile() async throws {
        let corrupt = work.appendingPathComponent("broken.jpeg")
        try Data((0..<4096).map { UInt8($0 & 0xFF) }).write(to: corrupt)

        let model = makeModel()
        model.addFiles([corrupt])
        model.start()
        try await waitUntilFinished(model)

        let item = try XCTUnwrap(model.items.first)
        let savedPasteboard = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let savedPasteboard { NSPasteboard.general.setString(savedPasteboard, forType: .string) }
        }
        model.copyErrorDetails(for: item)
        let copied = try XCTUnwrap(NSPasteboard.general.string(forType: .string))
        XCTAssertTrue(copied.contains("File: broken.jpeg"), copied)
        XCTAssertTrue(copied.contains("Reason: Tool error"), copied)
        XCTAssertTrue(copied.contains("Message: sips failed"), copied)
        XCTAssertTrue(copied.contains("Suggested fix:"), copied)
    }

    func testHonestHeaderSummaryAndNotificationsWhenAllFail() async throws {
        // Static notification coverage for every outcome combination.
        let mixed = CompressorModel.completionNotification(saved: 12_000_000, compressed: 3, failed: 2)
        XCTAssertEqual(mixed.title, "Compressor finished with errors")
        XCTAssertTrue(mixed.body.contains("across 3 items · 2 failed."), mixed.body)

        let allOk = CompressorModel.completionNotification(saved: 5_000_000, compressed: 1, failed: 0)
        XCTAssertEqual(allOk.title, "Compressor finished")
        XCTAssertFalse(allOk.body.contains("failed"))

        let optimal = CompressorModel.completionNotification(saved: 0, compressed: 0, failed: 0)
        XCTAssertEqual(optimal.body, "Nothing could be made smaller without losing quality.")

        let cancelled = CompressorModel.completionNotification(saved: 0, compressed: 0, failed: 0, cancelledOnly: true)
        XCTAssertEqual(cancelled.title, "Compressor cancelled")

        // End-to-end all-failed batch.
        let bad1 = work.appendingPathComponent("bad1.jpeg")
        let bad2 = work.appendingPathComponent("bad2.jpeg")
        try Data((0..<2048).map { UInt8($0 & 0xFF) }).write(to: bad1)
        try Data((0..<2048).map { UInt8($0 & 0xFF) }).write(to: bad2)

        var notifications: [(title: String, body: String)] = []
        let model = makeModel(onAction: { action in
            if case .notify(let title, let body) = action { notifications.append((title, body)) }
        })
        model.addFiles([bad1, bad2])
        model.start()
        try await waitUntilFinished(model)

        XCTAssertEqual(model.failedCount, 2)
        XCTAssertEqual(model.retryableFailedCount, 2)
        XCTAssertEqual(model.headerSummary, "2 failed")
        XCTAssertEqual(notifications.last?.title, "Compressor finished with errors")
        XCTAssertEqual(notifications.last?.body, "2 items failed to compress.")
    }

    func testCancelledJobReturnsToPendingAndIsNeverCountedAsFailed() async throws {
        let ffmpeg = try XCTUnwrap(Tools.find("ffmpeg"))
        let clip = work.appendingPathComponent("slow.mov")
        _ = await runProcess(ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "mandelbrot=s=1920x1080:r=30",
                                      "-vf", "noise=alls=8:allf=t", "-t", "15", "-c:v", "libx264", "-crf", "8",
                                      "-preset", "ultrafast", clip.path])

        var notifications: [(title: String, body: String)] = []
        let model = makeModel(onAction: { action in
            if case .notify(let title, let body) = action { notifications.append((title, body)) }
        })
        model.addFiles([clip])
        model.start()

        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertFalse(model.canRetryFailed, "retry must be unavailable while running")
        model.cancel()
        try await waitUntilFinished(model)

        XCTAssertTrue(model.items[0].isPending, "cancelled row must return to pending, never failed")
        XCTAssertFalse(model.items[0].isFailed)
        XCTAssertEqual(model.failedCount, 0)
        XCTAssertEqual(model.retryableFailedCount, 0)
        XCTAssertNil(model.headerSummary)
        XCTAssertEqual(notifications.last?.title, "Compressor cancelled")
    }

    func testFolderFailureDisplayCapsAtThreeWhileCopyDetailsKeepsFullList() async throws {
        // Direct cap check: <= 3 shows all with no overflow note.
        let sampleFailure = CompressionFailure(reason: .toolError, message: "bad", suggestion: "fix")
        let three = (1...3).map { CompressionResult.FileFailure(relativePath: "f\($0).jpg", failure: sampleFailure) }
        let previewThree = CompressionResult.previewFileFailures(three)
        XCTAssertEqual(previewThree.shown.count, 3)
        XCTAssertNil(previewThree.overflowNote)

        // End-to-end folder with 1 good file and 5 corrupt files.
        let folder = work.appendingPathComponent("ManyFails", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try makeText(at: folder.appendingPathComponent("good.txt"))
        for i in 1...5 {
            try Data((0..<2048).map { UInt8(($0 + i) & 0xFF) })
                .write(to: folder.appendingPathComponent("broken-\(i).jpeg"))
        }

        let model = makeModel()
        model.addFiles([folder])
        model.setFolderMode(try XCTUnwrap(model.items.first?.id), .contents)
        model.start()
        try await waitUntilFinished(model)

        let item = try XCTUnwrap(model.items.first)
        XCTAssertTrue(item.hasErrorDetails)
        guard case .done(let result) = item.state else { return XCTFail("folder not done") }
        XCTAssertEqual(result.fileFailures.count, 5)

        let preview = CompressionResult.previewFileFailures(result.fileFailures)
        XCTAssertEqual(preview.shown.count, 3)
        XCTAssertEqual(preview.overflowNote, "and 2 more — use Copy details for the full list")

        let details = try XCTUnwrap(model.errorDetails(for: item))
        for i in 1...5 {
            XCTAssertTrue(details.contains("broken-\(i).jpeg"), "Copy details must keep full list: \(details)")
        }
    }

    func testAddFilesAfterFinishedBatchDiscardsKeptFailedImports() async throws {
        let model = makeModel(engineToolFinder: { name in name == "gs" ? nil : Tools.find(name) })
        let imports = DropImporter.importsDirectory(in: data)
        let source = work.appendingPathComponent("dropped.pdf")
        try await makePDF(at: source)
        let received = try DropImporter.copyIntoStorage(source, linkedName: "dropped.pdf",
                                                        suggestedName: nil, type: .pdf, imports: imports).get()

        model.addFiles([received.url], imported: true)
        model.start()
        try await waitUntilFinished(model)

        XCTAssertTrue(FileManager.default.fileExists(atPath: received.url.path),
                      "failed imported copy stays available for retry")

        // Adding new files clears the finished batch and must discard the old imported copy.
        let fresh = work.appendingPathComponent("fresh.txt")
        try makeText(at: fresh)
        model.addFiles([fresh])

        XCTAssertFalse(FileManager.default.fileExists(atPath: received.url.path),
                       "addFiles clearing a finished batch must discard kept failed imports")
        XCTAssertEqual(model.items.map(\.name), ["fresh.txt"])
    }

    func testRemovingEveryRowMidBatchNotifiesThatBatchWasStopped() async throws {
        let ffmpeg = try XCTUnwrap(Tools.find("ffmpeg"))
        let clip = work.appendingPathComponent("remove-all.mov")
        _ = await runProcess(ffmpeg, ["-v", "error", "-y", "-f", "lavfi", "-i", "mandelbrot=s=1920x1080:r=30",
                                      "-vf", "noise=alls=8:allf=t", "-t", "15", "-c:v", "libx264", "-crf", "8",
                                      "-preset", "ultrafast", clip.path])

        var notifications: [(title: String, body: String)] = []
        let model = makeModel(onAction: { action in
            if case .notify(let title, let body) = action { notifications.append((title, body)) }
        })
        model.addFiles([clip])
        let clipID = try XCTUnwrap(model.items.first?.id)
        model.start()

        try await Task.sleep(nanoseconds: 1_000_000_000)
        model.remove(clipID)
        try await waitUntilFinished(model)

        XCTAssertTrue(model.items.isEmpty)
        XCTAssertEqual(notifications.last?.title, "Compressor stopped")
        XCTAssertEqual(notifications.last?.body, "The batch was stopped.")
    }

    func testFolderFailedFilesAreSortedByRelativePathInPreviewAndCopyDetails() async throws {
        // Direct preview sorting check regardless of input order.
        let sample = CompressionFailure(reason: .toolError, message: "bad", suggestion: "fix")
        let unsorted = ["z/last.jpg", "a/first.jpg", "m/mid.jpg", "b/second.jpg"].map {
            CompressionResult.FileFailure(relativePath: $0, failure: sample)
        }
        let preview = CompressionResult.previewFileFailures(unsorted)
        XCTAssertEqual(preview.shown.map(\.relativePath), ["a/first.jpg", "b/second.jpg", "m/mid.jpg"])
        XCTAssertEqual(preview.overflowNote, "and 1 more — use Copy details for the full list")

        // End-to-end parallel folder batch: failed files must be sorted deterministically by relative path.
        let folder = work.appendingPathComponent("SortedFails", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try makeText(at: folder.appendingPathComponent("good.txt"))
        let paths = ["z/z.jpeg", "a/a.jpeg", "m/m.jpeg", "b/b.jpeg"]
        for (i, rel) in paths.enumerated() {
            let fileURL = folder.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((0..<2048).map { UInt8(($0 + i) & 0xFF) }).write(to: fileURL)
        }

        let model = makeModel()
        model.addFiles([folder])
        model.setFolderMode(try XCTUnwrap(model.items.first?.id), .contents)
        model.start()
        try await waitUntilFinished(model)

        let item = try XCTUnwrap(model.items.first)
        guard case .done(let result) = item.state else { return XCTFail("folder not done") }
        let expected = ["a/a.jpeg", "b/b.jpeg", "m/m.jpeg", "z/z.jpeg"]
        XCTAssertEqual(result.fileFailures.map(\.relativePath), expected)

        let details = try XCTUnwrap(model.errorDetails(for: item))
        let ranges = try expected.map { path in try XCTUnwrap(details.range(of: "- \(path)"), "missing \(path)") }
        for i in 0..<(ranges.count - 1) {
            XCTAssertLessThan(ranges[i].lowerBound, ranges[i + 1].lowerBound,
                              "Copy details must list failed files sorted by relative path:\n\(details)")
        }
    }
}

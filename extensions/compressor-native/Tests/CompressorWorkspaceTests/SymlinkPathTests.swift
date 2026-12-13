import Foundation
import os
import XCTest
@testable import CompressorWorkspace

/// Path checks must compare real locations, so a folder reached through a
/// symbolic link counts as the same folder as its target.
final class SymlinkPathTests: XCTestCase {
    private var work: URL!
    private var real: URL!
    private var link: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory
            .appendingPathComponent("symlinks-\(UUID().uuidString)", isDirectory: true)
        real = work.appendingPathComponent("Real", isDirectory: true)
        link = work.appendingPathComponent("Link", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        CompressionEngine.resetNameReservations()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
    }

    private func compressibleText(at url: URL) throws -> Data {
        let data = Data(String(repeating: "compress me please ", count: 40_000).utf8)
        try data.write(to: url)
        return data
    }

    func testResolvedPathTreatsLinkAndTargetAsTheSameFolder() {
        XCTAssertEqual(CompressionEngine.resolvedPath(link), CompressionEngine.resolvedPath(real))
        XCTAssertTrue(CompressionEngine.isInside(link, real))
        XCTAssertTrue(CompressionEngine.isInside(real, link))
    }

    func testFoldersThatDontExistYetStayNestedThroughALink() {
        // Mirror folders are checked before they are created; a path that
        // doesn't exist yet must still resolve consistently with its parent.
        let notYetCreated = link.appendingPathComponent("Album/Sub/Nested", isDirectory: true)
        XCTAssertTrue(CompressionEngine.isInside(notYetCreated, real))
        XCTAssertTrue(CompressionEngine.isInside(notYetCreated, link.appendingPathComponent("Album")))
        XCTAssertEqual(CompressionEngine.resolvedPath(notYetCreated),
                       CompressionEngine.resolvedPath(real) + "/Album/Sub/Nested")
        XCTAssertFalse(CompressionEngine.isInside(work.appendingPathComponent("Real2"), real),
                       "a sibling whose name merely starts the same is not inside")
    }

    func testDestinationInsideSourceIsCaughtThroughALink() async throws {
        // Compress Real into Link/Out, which is really Real/Out.
        let destination = link.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        _ = try compressibleText(at: real.appendingPathComponent("notes.txt"))

        let result = await CompressionEngine(destination: destination).compress(real, isDirectory: true) { _ in }
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.failure?.reason, .destinationInsideSource)

        XCTAssertThrowsError(try FolderExpansion.units(for: real, owner: UUID(), into: destination)) { error in
            XCTAssertEqual((error as? CompressionFailure)?.reason, .destinationInsideSource)
        }
    }

    func testOriginalAlreadyInDestinationThroughALinkIsNotDuplicatedOrTrashed() async throws {
        // The file lives in Real; the destination is chosen as Link (the same folder).
        let original = real.appendingPathComponent("notes.txt")
        let bytes = try compressibleText(at: original)
        let trashed = OSAllocatedUnfairLock(initialState: false)
        let engine = CompressionEngine(destination: link, trashOriginal: true, trash: { _ in
            trashed.withLock { $0 = true }
        })

        let result = await engine.compress(original, isDirectory: false) { _ in }
        XCTAssertEqual(result.status, .compressed)
        XCTAssertFalse(trashed.withLock { $0 }, "an original already in the destination must never be trashed")
        XCTAssertEqual(try Data(contentsOf: original), bytes, "the original must be untouched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: real.appendingPathComponent("notes (1).txt").path),
                       "no duplicate copy of the original should be made")
        XCTAssertEqual(result.trashNote, "Original kept: it is already in the destination folder.")
    }

    func testFolderExpansionIntoALinkedDestinationCleansUpEveryCreatedFolder() throws {
        // Regression guard for the naive fix: with Foundation's resolver, folders
        // that didn't exist yet stopped counting as inside the mirror root, so
        // they weren't recorded and were left behind after a failure.
        let folder = work.appendingPathComponent("Album", isDirectory: true)
        let nested = folder.appendingPathComponent("Sub1/Nested", isDirectory: true)
        let other = folder.appendingPathComponent("Sub2", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        _ = try compressibleText(at: nested.appendingPathComponent("a.txt"))
        _ = try compressibleText(at: other.appendingPathComponent("b.txt"))

        var created = 0
        XCTAssertThrowsError(
            try FolderExpansion.units(for: folder, owner: UUID(), into: link) { target in
                if created == 0 {
                    created += 1
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                } else {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: real.path), [],
                       "every folder created in the linked destination should be removed")
    }
}

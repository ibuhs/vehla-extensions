import AppKit
import SwiftUI
import XCTest
import VehlaNativeUISDK
@testable import CompressorWorkspace

/// The view must never ask for more width than Vehla's window gives it.
@MainActor
final class SizingTests: XCTestCase {
    func testViewFitsMinimumWindowWidth() throws {
        let theme = VehlaWorkspaceTheme(isDark: true, accentColor: .systemBlue, primaryTextColor: .white,
                                        secondaryTextColor: .gray, surfaceColor: .darkGray, backgroundColor: .black)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sizing-\(UUID().uuidString)")
        let long = work.appendingPathComponent("A/very/long/destination/folder/name/that/goes/on/and/on/forever/and/ever")
        try FileManager.default.createDirectory(at: long, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["destination": long.path])
            .write(to: work.appendingPathComponent("state.json"))
        let file = work.appendingPathComponent("An extremely long file name that keeps going and going and going for ages.mov")
        try Data(count: 10).write(to: file)

        let context = VehlaWorkspaceContext(
            packageID: "x", workspaceID: "compressor", dataDirectory: work,
            launchRequest: VehlaWorkspaceLaunchRequest(), theme: theme,
            secretLookup: { _ in nil }, actionHandler: { _ in })
        let model = CompressorModel(context: context)
        let host = NSHostingView(rootView: CompressorWorkspaceView(model: model, themeBox: ThemeBox(theme: theme)))

        for label in ["empty", "queued"] {
            if label == "queued" { model.addFiles([file]) }
            let width = host.fittingSize.width
            print("FITTING \(label): \(width)")
            XCTAssertLessThanOrEqual(width, 560, "\(label) state is wider than the minimum window")
        }
        try? FileManager.default.removeItem(at: work)
    }

    func testFailedStateFitsMinimumWindowWidth() async throws {
        let theme = VehlaWorkspaceTheme(isDark: true, accentColor: .systemBlue, primaryTextColor: .white,
                                        secondaryTextColor: .gray, surfaceColor: .darkGray, backgroundColor: .black)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("sizing-failed-\(UUID().uuidString)")
        let out = work.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        try JSONSerialization.data(withJSONObject: ["destination": out.path])
            .write(to: work.appendingPathComponent("state.json"))

        let okFile = work.appendingPathComponent("notes.txt")
        try String(repeating: "compress me please ", count: 30_000).write(to: okFile, atomically: true, encoding: .utf8)
        let corrupt = work.appendingPathComponent("An extremely long corrupt image name that keeps going and going.jpeg")
        try Data((0..<2048).map { UInt8($0 & 0xFF) }).write(to: corrupt)

        let context = VehlaWorkspaceContext(
            packageID: "x", workspaceID: "compressor", dataDirectory: work,
            launchRequest: VehlaWorkspaceLaunchRequest(), theme: theme,
            secretLookup: { _ in nil }, actionHandler: { _ in })
        let model = CompressorModel(context: context)
        model.openWhenDone = false
        model.addFiles([okFile, corrupt])
        model.start()
        while model.phase == .running { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(model.retryableFailedCount, 1)

        let host = NSHostingView(rootView: CompressorWorkspaceView(model: model, themeBox: ThemeBox(theme: theme)))
        let width = host.fittingSize.width
        print("FITTING failed: \(width)")
        XCTAssertLessThanOrEqual(width, 560, "failed state with Retry button and header summary must fit minimum window")
    }
}

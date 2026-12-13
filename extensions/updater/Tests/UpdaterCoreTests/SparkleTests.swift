import CryptoKit
import Foundation
import Testing
@testable import UpdaterCore

/// A pretend Sparkle app, and releases of it in every kind of download, signed with a key made for the test.
final class Release: @unchecked Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("sparkle-\(UUID().uuidString)")
    let key = Curve25519.Signing.PrivateKey()
    let bundleID = "com.example.tool"
    var app: String { root.appendingPathComponent("Applications/Tool.app").path }
    var backups: URL { root.appendingPathComponent("Backups") }
    var builds: URL { root.appendingPathComponent("Builds") }

    init(installed build: String = "100") throws {
        try FileManager.default.createDirectory(at: builds, withIntermediateDirectories: true)
        try makeApp(at: app, build: build, version: "1.0")
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    func makeApp(at path: String, build: String, version: String, bundleID: String? = nil) throws {
        let contents = URL(fileURLWithPath: path).appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": bundleID ?? self.bundleID, "CFBundleVersion": build,
                                   "CFBundleShortVersionString": version, "SUPublicEDKey": publicKey,
                                   "CFBundleExecutable": "Tool"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: contents.appendingPathComponent("MacOS/Tool"))
    }

    enum Kind { case zip, tarball, diskImage }

    /// Builds a release and returns its file.
    func archive(build: String, version: String, kind: Kind = .zip, bundleID: String? = nil) async throws -> URL {
        let folder = builds.appendingPathComponent("\(build)-\(UUID().uuidString)")
        try makeApp(at: folder.appendingPathComponent("Tool.app").path, build: build, version: version, bundleID: bundleID)
        let file: URL
        let result: CommandResult
        switch kind {
        case .zip:
            file = builds.appendingPathComponent("\(build).zip")
            result = await Shell.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", folder.appendingPathComponent("Tool.app").path, file.path])
        case .tarball:
            file = builds.appendingPathComponent("\(build).tar.xz")
            result = await Shell.run("/usr/bin/tar", ["-cJf", file.path, "-C", folder.path, "Tool.app"])
        case .diskImage:
            file = builds.appendingPathComponent("\(build).dmg")
            result = await Shell.run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", folder.path, "-format", "UDZO",
                                                          "-volname", "Tool", file.path], timeout: 120)
        }
        try #require(result.status == 0, "\(result.errors)")
        return file
    }

    func signature(_ file: URL, with key: Curve25519.Signing.PrivateKey? = nil) throws -> String {
        try (key ?? self.key).signature(for: Data(contentsOf: file)).base64EncodedString()
    }

    var build: String? { SparkleInstaller.read(app)?.build }
    var savedCopies: [String] { (try? FileManager.default.subpathsOfDirectory(atPath: backups.path))?.filter { $0.hasSuffix("Tool.app") } ?? [] }
}

/// What the installer asked of the app's life cycle.
private final class Life: @unchecked Sendable {
    private let lock = NSLock()
    private var _running: Bool
    private(set) var quits = 0, launches = 0
    let quitWorks: Bool
    init(running: Bool, quitWorks: Bool = true) { _running = running; self.quitWorks = quitWorks }
    var running: Bool { lock.lock(); defer { lock.unlock() }; return _running }
    func quit() -> Bool { lock.lock(); defer { lock.unlock() }; quits += 1; if quitWorks { _running = false }; return quitWorks }
    func launch() { lock.lock(); launches += 1; _running = true; lock.unlock() }
}

@Suite struct SparkleFeedTests {
    private static let signature = Data(repeating: 7, count: 64).base64EncodedString()

    private func feed(_ items: String) -> Data {
        Data(#"<?xml version="1.0"?><rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>\#(items)</channel></rss>"#.utf8)
    }

    @Test func readsTheSignedDownloadOfTheNewestRelease() throws {
        let data = feed("""
        <item><sparkle:version>10</sparkle:version><sparkle:shortVersionString>1.0</sparkle:shortVersionString>
          <enclosure url="https://example.com/Tool-1.0.zip" length="1234" sparkle:edSignature="\(Self.signature)"/></item>
        <item><sparkle:version>20</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString>
          <enclosure url="https://example.com/Tool-2.0.exe" sparkle:os="windows" sparkle:edSignature="\(Self.signature)"/>
          <enclosure url="https://example.com/Tool-2.0.zip" length="5678" sparkle:os="macos" sparkle:edSignature="\(Self.signature)"/>
          <sparkle:deltas><enclosure url="https://example.com/delta" sparkle:edSignature="\(Self.signature)"/></sparkle:deltas></item>
        """)
        let item = try #require(Appcast.newest(in: data, systemVersion: "27"))
        #expect(item.display == "2.0")
        #expect(item.download == SparkleDownload(url: URL(string: "https://example.com/Tool-2.0.zip")!, signature: Self.signature, length: 5678))
    }

    @Test(arguments: [
        #"url="http://example.com/a.zip" sparkle:edSignature="SIG""#,                                  // not https
        #"url="https://example.com/a.zip""#,                                                            // unsigned
        #"url="https://example.com/a.zip" sparkle:edSignature="c2hvcnQ=""#,                              // not a signature
        #"url="https://example.com/a.pkg" sparkle:edSignature="SIG""#,                                  // a package
        #"url="https://example.com/a" sparkle:installationType="package" sparkle:edSignature="SIG""#,
        #"url="https://example.com/a" sparkle:installationType="interactive-package" sparkle:edSignature="SIG""#,
    ])
    func leavesOutDownloadsItShouldNotInstall(enclosure: String) throws {
        let data = feed(#"<item><sparkle:version>2</sparkle:version><enclosure \#(enclosure.replacingOccurrences(of: "SIG", with: Self.signature))/></item>"#)
        let item = try #require(Appcast.newest(in: data, systemVersion: "27"))
        #expect(item.download == nil)
    }

    /// As Dia's feed writes it: Sparkle's namespace as the default, with no "sparkle:" before each name.
    @Test func ignoresDeltasInFeedsWrittenWithoutPrefixes() throws {
        let ns = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        let data = feed("""
        <item><version xmlns="\(ns)">93049</version><shortVersionString xmlns="\(ns)">1.61.0</shortVersionString>
          <minimumSystemVersion xmlns="\(ns)">99.0</minimumSystemVersion></item>
        <item><version xmlns="\(ns)">93000</version>
          <enclosure url="https://example.com/Dia-full.zip" sparkle:version="93000" sparkle:edSignature="\(Self.signature)"></enclosure>
          <deltas xmlns="\(ns)">
            <enclosure url="https://example.com/Dia-from-1-to-93000.delta" sparkle:deltaFrom="1" sparkle:edSignature="\(Self.signature)"></enclosure>
          </deltas>
          <enclosure url="https://example.com/stray.delta" sparkle:deltaFrom="2" sparkle:edSignature="\(Self.signature)"/></item>
        """)
        let item = try #require(Appcast.newest(in: data, systemVersion: "27"))
        #expect(item.build == "93000")      // the other needs macOS 99
        #expect(item.download?.url.lastPathComponent == "Dia-full.zip")
    }

    @Test func skipsAppleSiliconOnlyReleasesOnIntel() throws {
        let data = feed("""
        <item><sparkle:version>1</sparkle:version></item>
        <item><sparkle:version>2</sparkle:version><sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements></item>
        """)
        #expect(Appcast.newest(in: data, systemVersion: "27", appleSilicon: true)?.build == "2")
        #expect(Appcast.newest(in: data, systemVersion: "27", appleSilicon: false)?.build == "1")
    }

    @Test func installsOnlyWithTheAppsKeyAndNotOverAPaidUpgrade() throws {
        let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        var item = AppcastItem()
        item.build = "300"
        item.download = SparkleDownload(url: URL(string: "https://example.com/a.zip")!, signature: Self.signature)
        let app = InstalledApp(path: "/a.app", name: "A", bundleID: "a", version: "1", build: "100", edKey: key)
        #expect(Appcast.installable(item, for: app) != nil)
        var keyless = app; keyless.edKey = nil
        #expect(Appcast.installable(item, for: keyless) == nil)
        var bad = app; bad.edKey = "bm90IGEga2V5"
        #expect(Appcast.installable(item, for: bad) == nil)
        item.minimumAutoupdate = "200"     // Sparkle itself won't install this over build 100
        #expect(Appcast.installable(item, for: app) == nil)
        var newer = app; newer.build = "250"
        #expect(Appcast.installable(item, for: newer) != nil)
    }

    @Test func theRowInstallsWhenItCanAndOpensTheAppWhenItCant() throws {
        let release = try Release()
        var item = AppcastItem()
        item.build = "200"; item.short = "2.0"
        item.download = SparkleDownload(url: URL(string: "https://example.com/a.zip")!, signature: Self.signature)
        let app = try #require(SparkleInstaller.read(release.app))
        let signed: (String) -> String? = { _ in "ABCDE12345" }
        guard case .sparkleInstall(let path, _) = Scanner.sparkleAction(item, app: app, team: signed) else {
            Issue.record("not installed here"); return
        }
        #expect(path == release.app)
        // Not signed by a registered developer: its own updater, as before.
        #expect(Scanner.sparkleAction(item, app: app, team: { _ in nil }) == .openApp(path: release.app))
        var store = app; store.fromAppStore = true
        #expect(Scanner.sparkleAction(item, app: store, team: signed) == .openApp(path: release.app))
        item.download = nil
        #expect(Scanner.sparkleAction(item, app: app, team: signed) == .openApp(path: release.app))
        // A folder Updater can't write to.
        #expect(!SparkleInstaller.canReplace("/System/Applications/Calculator.app"))
    }

    @Test func anInstallRowIsOneClickAndSurvivesASave() throws {
        let download = SparkleDownload(url: URL(string: "https://example.com/a.zip")!, signature: Self.signature, length: 9)
        let update = Update(name: "A", installed: "1", latest: "2", source: .sparkle,
                            action: .sparkleInstall(path: "/Applications/A.app", download: download), appPath: "/Applications/A.app")
        #expect(update.isOneClick && update.action.title == "Update")
        let decoded = try JSONDecoder().decode(Update.self, from: JSONEncoder().encode(update))
        #expect(decoded == update)
    }
}

@Suite struct SparkleInstallTests {
    private let team = "ABCDE12345"
    private var trust: SparkleInstaller.Trust {
        let team = team
        return .init(teamID: { _ in team }, isSigned: { path, expected in expected == team && FileManager.default.fileExists(atPath: path) })
    }

    private func installer(_ release: Release, life: Life = Life(running: false), trust: SparkleInstaller.Trust? = nil,
                           file: URL) -> SparkleInstaller {
        SparkleInstaller(backups: release.backups, isRunning: { _ in life.running }, quit: { _ in life.quit() },
                         launch: { _ in life.launch() }, trust: trust ?? self.trust,
                         fetch: { _, to in try FileManager.default.copyItem(at: file, to: to) }, settle: .zero)
    }

    private func update(_ release: Release, _ file: URL, signature: String) -> (Update, SparkleDownload) {
        let download = SparkleDownload(url: URL(string: "https://example.com/\(file.lastPathComponent)")!, signature: signature)
        return (Update(name: "Tool", installed: "1.0", latest: "2.0", source: .sparkle,
                       action: .sparkleInstall(path: release.app, download: download), appPath: release.app,
                       bundleID: release.bundleID), download)
    }

    private func run(_ release: Release, _ file: URL, signature: String? = nil, life: Life = Life(running: false),
                     trust: SparkleInstaller.Trust? = nil) async throws -> JobResult {
        let (update, download) = update(release, file, signature: try signature ?? release.signature(file))
        return await installer(release, life: life, trust: trust, file: file).install(update, path: release.app, download: download)
    }

    private func message(_ r: JobResult) -> String? { if case .failed(let f) = r { return f.message }; return nil }

    @Test(arguments: [Release.Kind.zip, .tarball, .diskImage])
    func installsASignedReleaseAndKeepsTheOldCopy(kind: Release.Kind) async throws {
        let release = try Release()
        let file = try await release.archive(build: "200", version: "2.0", kind: kind)
        let result = try await run(release, file)
        #expect(result == .done("Tool updated to 2.0"))
        #expect(release.build == "200")
        #expect(release.savedCopies.count == 1)
        // Nothing is left in the temporary folder.
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: release.root.appendingPathComponent("Applications").path)) ?? []
        #expect(leftovers == ["Tool.app"])
    }

    @Test func refusesADownloadThatIsNotSignedWithTheAppsKey() async throws {
        let release = try Release()
        let file = try await release.archive(build: "200", version: "2.0")
        let result = try await run(release, file, signature: release.signature(file, with: Curve25519.Signing.PrivateKey()))
        #expect(message(result)?.contains("doesn't match Tool's signature") == true)
        #expect(release.build == "100" && release.savedCopies.isEmpty)
    }

    @Test func refusesADownloadChangedAfterSigning() async throws {
        let release = try Release()
        let file = try await release.archive(build: "200", version: "2.0")
        let signature = try release.signature(file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data([0])); try handle.close()
        let result = try await run(release, file, signature: signature)
        #expect(message(result)?.contains("signature") == true && release.build == "100")
    }

    @Test func refusesACopyFromAnotherDeveloper() async throws {
        let release = try Release()
        let file = try await release.archive(build: "200", version: "2.0")
        let other = SparkleInstaller.Trust(teamID: { _ in "ABCDE12345" }, isSigned: { _, _ in false })
        let result = try await run(release, file, trust: other)
        #expect(message(result)?.contains("isn't signed by Tool's developer") == true && release.build == "100")
        let unsigned = SparkleInstaller.Trust(teamID: { _ in nil }, isSigned: { _, _ in true })
        let second = try await run(release, file, trust: unsigned)
        #expect(message(second)?.contains("registered developer") == true && release.build == "100")
    }

    @Test func refusesAnotherAppAndOlderReleases() async throws {
        let release = try Release()
        let stranger = try await release.archive(build: "200", version: "2.0", bundleID: "com.example.other")
        #expect(message(try await run(release, stranger))?.contains("doesn't contain Tool") == true)
        let older = try await release.archive(build: "90", version: "0.9")
        #expect(message(try await run(release, older))?.contains("older than your copy") == true)
        let same = try await release.archive(build: "100", version: "1.0")
        #expect(try await run(release, same) == .done("Tool is already up to date"))
        #expect(release.build == "100" && release.savedCopies.isEmpty)
    }

    @Test func refusesInstallerPackagesAndUnknownFiles() async throws {
        let release = try Release()
        let package = release.builds.appendingPathComponent("a.pkg")
        try Data("xar!".utf8 + Data(repeating: 1, count: 600)).write(to: package)
        #expect(message(try await run(release, package))?.contains("installer package") == true)
        let junk = release.builds.appendingPathComponent("junk")
        try Data(repeating: 9, count: 2000).write(to: junk)
        #expect(message(try await run(release, junk))?.contains("can't open this kind") == true)
        #expect(release.build == "100")
    }

    @Test func quitsAnOpenAppAndOpensItAgain() async throws {
        let release = try Release()
        let file = try await release.archive(build: "200", version: "2.0")
        let life = Life(running: true)
        #expect(try await run(release, file, life: life) == .done("Tool updated to 2.0"))
        #expect(life.quits == 1 && life.launches == 1 && release.build == "200")
    }

    @Test func leavesAnAppThatWontQuitAlone() async throws {
        let release = try Release()
        let file = try await release.archive(build: "200", version: "2.0")
        let life = Life(running: true, quitWorks: false)
        let result = try await run(release, file, life: life)
        #expect(message(result)?.contains("didn't quit") == true)
        #expect(life.launches == 0 && release.build == "100")
    }

    @Test func aFailedDownloadChangesNothing() async throws {
        let release = try Release()
        let file = try await release.archive(build: "200", version: "2.0")
        let (update, download) = update(release, file, signature: try release.signature(file))
        let failing = SparkleInstaller(backups: release.backups, isRunning: { _ in false }, quit: { _ in true }, launch: { _ in },
                                       trust: trust, fetch: { _, _ in throw SparkleError("The download failed (the server said 404).") },
                                       settle: .zero)
        let result = await failing.install(update, path: release.app, download: download)
        #expect(message(result) == "The download failed (the server said 404).")
        #expect(release.build == "100")
    }

    @Test func aMissingAppIsReportedNotInstalled() async throws {
        let release = try Release()
        let file = try await release.archive(build: "200", version: "2.0")
        try FileManager.default.removeItem(atPath: release.app)
        #expect(message(try await run(release, file))?.contains("isn't where it was") == true)
        #expect(!FileManager.default.fileExists(atPath: release.app))
    }

    @Test func aSwapThatFailsHalfWayPutsYourCopyBack() throws {
        let release = try Release()
        let aside = release.root.appendingPathComponent("aside/Tool.app")
        let missing = release.root.appendingPathComponent("nowhere/Tool.app")
        #expect(throws: (any Error).self) {
            try SparkleInstaller.swap(missing, into: URL(fileURLWithPath: release.app), keeping: aside)
        }
        #expect(release.build == "100" && !FileManager.default.fileExists(atPath: aside.path))
    }

    @Test func findsTheAppOnlyByItsIdentifierAndNeverThroughLinks() throws {
        let release = try Release()
        let folder = release.root.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("inner"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("Link.app").path, withDestinationPath: release.app)
        #expect(SparkleInstaller.findApp(in: folder, bundleID: release.bundleID) == nil)
        try release.makeApp(at: folder.appendingPathComponent("inner/Tool.app").path, build: "2", version: "2")
        #expect(SparkleInstaller.findApp(in: folder, bundleID: release.bundleID)?.lastPathComponent == "Tool.app")
        #expect(SparkleInstaller.findApp(in: folder, bundleID: "com.example.other") == nil)
    }

    @Test func codeSigningChecksTeamsSafely() {
        #expect(CodeSigning.isTeamID("62822VGDPR"))
        #expect(!CodeSigning.isTeamID("62822vgdpr") && !CodeSigning.isTeamID("A\" or 1") && !CodeSigning.isTeamID(""))
        // Apple's own apps have no developer team, and an unsigned folder has nothing to check.
        #expect(CodeSigning.teamID("/System/Applications/Calculator.app") == nil)
        #expect(!CodeSigning.isSigned("/System/Applications/Calculator.app", team: "62822VGDPR"))
        #expect(!CodeSigning.isSigned("/nonexistent.app", team: "62822VGDPR"))
    }

    @Test func archiveKindsAreReadFromTheFileNotItsName() async throws {
        let release = try Release()
        #expect(ArchiveKind.of(try await release.archive(build: "2", version: "2", kind: .zip)) == .zip)
        #expect(ArchiveKind.of(try await release.archive(build: "3", version: "3", kind: .tarball)) == .tar)
        let image = try await release.archive(build: "4", version: "4", kind: .diskImage)
        let renamed = release.builds.appendingPathComponent("download")
        try FileManager.default.moveItem(at: image, to: renamed)
        #expect(ArchiveKind.of(renamed) == .diskImage)
        #expect(ArchiveKind.of(URL(fileURLWithPath: "/nonexistent")) == .unknown)
    }
}

/// The whole path, for real: an old NotchNook Pro from its own feed is installed in a scratch folder, then updated to
/// the newest release by the installer, with real downloads and Apple's code-signing checks. Never touches /Applications.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["UPDATER_LIVE"] == "1"))
struct SparkleLiveTests {
    @Test func updatesARealSparkleAppEndToEnd() async throws {
        let feedURL = URL(string: "https://notchnook-v2-licensing.lo-cafe-public.workers.dev/updates/v2/appcast.xml")!
        let key = "e1V/e/xly9fN/JhAxxDQ7fJtDTYZSpH8m+i3r9N7H4E="
        let (feed, _) = try await URLSession.shared.data(from: feedURL)
        let newest = try #require(Appcast.newest(in: feed, systemVersion: "27"))
        let oldURL = URL(string: "https://notchnook-v2-licensing.lo-cafe-public.workers.dev/updates/v2/NotchNook-Pro-build2085.zip")!

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sparkle-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let zip = root.appendingPathComponent("old.zip")
        try await SparkleInstaller.download(oldURL, zip)
        let unzip = await Shell.run("/usr/bin/ditto", ["-x", "-k", zip.path, apps.path], timeout: 300)
        try #require(unzip.status == 0)
        let path = apps.appendingPathComponent("NotchNook Pro.app").path
        let old = try #require(Apps.read(path))
        #expect(old.build == "2085" && old.edKey == key)
        #expect(CodeSigning.teamID(path) == "62822VGDPR" && CodeSigning.isSigned(path, team: "62822VGDPR"))
        #expect(!CodeSigning.isSigned(path, team: "ABCDE12345"))

        guard case .sparkleInstall(let target, let download) = Scanner.sparkleAction(newest, app: old) else {
            Issue.record("Updater wouldn't install it"); return
        }
        let update = Update(name: old.name, installed: old.version, latest: newest.display, source: .sparkle,
                            action: .sparkleInstall(path: target, download: download), appPath: path, bundleID: old.bundleID)
        let installer = SparkleInstaller(backups: root.appendingPathComponent("Backups"), isRunning: { _ in false },
                                         quit: { _ in false }, launch: { _ in })
        let result = await installer.install(update, path: path, download: download)
        #expect(result == .done("NotchNook Pro updated to \(newest.display)"))
        #expect(Apps.read(path)?.build == newest.build)
        #expect(CodeSigning.isSigned(path, team: "62822VGDPR"))
    }
}

import CoreServices
import CryptoKit
import Darwin
import Foundation
import Security

/// A release's full download, as an app's Sparkle feed lists it.
public struct SparkleDownload: Codable, Sendable, Equatable {
    public var url: URL
    /// The developer's EdDSA signature of the whole file, in base64.
    public var signature: String
    public var length: Int64?

    public init(url: URL, signature: String, length: Int64? = nil) {
        self.url = url; self.signature = signature; self.length = length
    }

    /// nil for anything Updater shouldn't install itself: no signature, not https, or an installer package (those
    /// need your password and run the developer's own scripts, so they stay with the app).
    init?(enclosure attributes: [String: String]) {
        guard let raw = attributes["url"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil,
              let signature = attributes["sparkle:edSignature"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              Self.signatureBytes(signature) != nil else { return nil }
        if let type = attributes["sparkle:installationType"]?.lowercased(), type != "application" { return nil }
        guard !["pkg", "mpkg"].contains(url.pathExtension.lowercased()) else { return nil }
        self.init(url: url, signature: signature, length: attributes["length"].flatMap { Int64($0) })
    }

    static func signatureBytes(_ text: String) -> Data? {
        guard let data = Data(base64Encoded: text), data.count == 64 else { return nil }
        return data
    }

    /// The app's `SUPublicEDKey`, when it is a real Ed25519 key.
    public static func publicKey(_ text: String?) -> Curve25519.Signing.PublicKey? {
        guard let text, let data = Data(base64Encoded: text), data.count == 32 else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: data)
    }
}

/// What a download turned out to be, from its first and last bytes rather than its name.
public enum ArchiveKind: Equatable, Sendable {
    case zip, tar, diskImage, installerPackage, unknown

    public static func of(_ file: URL) -> ArchiveKind {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return .unknown }
        defer { try? handle.close() }
        let head = [UInt8]((try? handle.read(upToCount: 512)) ?? Data())
        func starts(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            head.count >= offset + bytes.count && Array(head[offset ..< offset + bytes.count]) == bytes
        }
        if starts([0x50, 0x4B, 0x03, 0x04]) || starts([0x50, 0x4B, 0x05, 0x06]) { return .zip }
        if starts(Array("xar!".utf8)) { return .installerPackage }
        // gzip, bzip2, xz, or a plain tar
        if starts([0x1F, 0x8B]) || starts(Array("BZh".utf8)) || starts([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00])
            || starts(Array("ustar".utf8), at: 257) { return .tar }
        // A disk image ends with a 512-byte trailer that starts "koly".
        if let end = try? handle.seekToEnd(), end >= 512 {
            try? handle.seek(toOffset: end - 512)
            if let tail = try? handle.read(upToCount: 4), tail == Data("koly".utf8) { return .diskImage }
        }
        return .unknown
    }
}

/// Who signed an app, through Apple's code signing.
public enum CodeSigning {
    /// The developer's team, for an app signed with an Apple-issued certificate. nil for unsigned and ad-hoc apps.
    public static func teamID(_ path: String) -> String? {
        guard let code = staticCode(path) else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              let team = values[kSecCodeInfoTeamIdentifier as String] as? String, isTeamID(team) else { return nil }
        return team
    }

    /// Whole and unaltered, every architecture and everything nested inside it, and signed through Apple by `team`.
    public static func isSigned(_ path: String, team: String) -> Bool {
        guard isTeamID(team), let code = staticCode(path) else { return false }
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidityWithErrors(code, flags, requirement, nil) == errSecSuccess
    }

    /// Ten capital letters and digits, so it can go into a requirement safely.
    static func isTeamID(_ text: String) -> Bool {
        text.count == 10 && text.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }

    private static func staticCode(_ path: String) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }
}

/// Installs an update from an app's own Sparkle feed, with the same checks Sparkle makes:
///
/// 1. The download must carry the developer's EdDSA signature, made with the key inside the app you have.
/// 2. The new copy must be the same app, signed through Apple by the same developer team, and newer than yours.
/// 3. Only then is the app quit (politely, as ⌘Q would), swapped for the new copy, and reopened if it was open.
///
/// Nothing on disk changes before step 3. If the swap fails half way, your copy is put back; when it succeeds, the old
/// copy is kept in Updater's backups for a week.
public struct SparkleInstaller: Sendable {
    public typealias Fetch = @Sendable (_ from: URL, _ to: URL) async throws -> Void

    /// Who signed an app; replaceable in tests, where nothing can be signed by a real developer.
    public struct Trust: Sendable {
        public var teamID: @Sendable (String) -> String?
        public var isSigned: @Sendable (_ path: String, _ team: String) -> Bool
        public init(teamID: @escaping @Sendable (String) -> String?,
                    isSigned: @escaping @Sendable (String, String) -> Bool) {
            self.teamID = teamID; self.isSigned = isSigned
        }
        public static let apple = Trust(teamID: CodeSigning.teamID, isSigned: CodeSigning.isSigned)
    }

    let backups: URL
    let isRunning: @Sendable (String) async -> Bool
    /// Asks the app to quit and waits; false if it is still open.
    let quit: @Sendable (String) async -> Bool
    let launch: @Sendable (String) async -> Void
    let trust: Trust
    let fetch: Fetch
    /// How long to let the app's own updater start after the app quits.
    let settle: Duration

    public init(backups: URL, isRunning: @escaping @Sendable (String) async -> Bool,
                quit: @escaping @Sendable (String) async -> Bool, launch: @escaping @Sendable (String) async -> Void,
                trust: Trust = .apple, fetch: @escaping Fetch = SparkleInstaller.download, settle: Duration = .seconds(1)) {
        self.backups = backups; self.isRunning = isRunning; self.quit = quit; self.launch = launch
        self.trust = trust; self.fetch = fetch; self.settle = settle
    }

    public static let sizeLimit: Int64 = 4 << 30

    public func install(_ update: Update, path: String, download: SparkleDownload) async -> JobResult {
        let name = update.name
        func fail(_ message: String) -> JobResult { .failed(Failure(update: update, message: message, command: "")) }
        let instead = "Open \(name) to update it."

        // What is there now, read again: the list may be hours old.
        guard download.url.scheme == "https" else { return fail("The download address isn't secure.") }
        guard Runner.isApp(path), let app = Self.read(path) else {
            return fail("\(name) isn't where it was. Check for updates again.")
        }
        guard update.bundleID == nil || update.bundleID == app.bundleID else {
            return fail("A different app is at that place now. Check for updates again.")
        }
        guard !Self.isHost(path) else { return fail("Updater doesn't replace the app it runs in. \(instead)") }
        guard let key = SparkleDownload.publicKey(app.edKey) else {
            return fail("\(name) has no update signing key. \(instead)")
        }
        guard let team = trust.teamID(path) else {
            return fail("\(name) isn't signed by a registered developer, so a new copy can't be checked. \(instead)")
        }
        guard Self.canReplace(path) else { return fail("Updater can't change where \(name) is. \(instead)") }

        // Same disk as the app, so the swap at the end is a rename that can't be left half done.
        let fm = FileManager.default
        guard let work = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                     appropriateFor: URL(fileURLWithPath: path), create: true) else {
            return fail("Couldn't make a temporary folder for the download.")
        }
        defer { try? fm.removeItem(at: work) }

        let archive = work.appendingPathComponent("download")
        do { try await fetch(download.url, archive) } catch let error as SparkleError {
            return fail(error.message)
        } catch {
            return fail("The download failed. Check your connection and try again.")
        }
        if Task.isCancelled { return fail("Stopped before anything was changed.") }
        guard Self.verify(archive, signature: download.signature, key: key) else {
            return fail("The download doesn't match \(name)'s signature, so nothing was installed.")
        }

        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        let fresh: URL
        switch await Self.unpack(archive, into: unpacked, work: work, bundleID: app.bundleID, name: name) {
        case .failure(let error): return fail(error.message)
        case .success(let found): fresh = found
        }
        guard let next = Self.read(fresh.path), next.bundleID == app.bundleID else {
            return fail("The download doesn't contain \(name).")
        }
        guard trust.isSigned(fresh.path, team) else {
            return fail("The new copy isn't signed by \(name)'s developer, so nothing was installed.")
        }
        if Self.sameVersion(next, app) { return .done("\(name) is already up to date") }
        guard Self.isNewer(next, than: app) else {
            return fail("The download is older than your copy, so nothing was installed.")
        }
        // Downloaded and checked here, so macOS needn't ask again whether to open it.
        _ = await Shell.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", fresh.path], timeout: 60)
        if Task.isCancelled { return fail("Stopped before anything was changed.") }

        let wasRunning = await isRunning(path)
        if wasRunning {
            guard await quit(path) else { return fail("\(name) didn't quit. Quit it, then try again.") }
            try? await Task.sleep(for: settle)
        }
        // An app whose own updater has a release waiting installs it as it quits: let that finish first.
        guard await waitForOwnInstaller(path, bundleID: app.bundleID) else {
            return fail("\(name)'s own updater is still installing. Check again in a minute.")
        }
        guard let now = Self.read(path), now.bundleID == app.bundleID else {
            return fail("\(name) isn't where it was. Check for updates again.")
        }
        if now.build != app.build || now.version != app.version {
            if wasRunning, !(await isRunning(path)) { await launch(path) }
            return Self.isNewer(next, than: now) ? fail("\(name) changed while updating. Check for updates again.")
                                                 : .done("\(name) updated itself to \(now.version)")
        }
        guard !(await isRunning(path)) else { return fail("\(name) was opened again. Quit it, then try again.") }

        let old = work.appendingPathComponent("previous", isDirectory: true).appendingPathComponent((path as NSString).lastPathComponent)
        do {
            try Self.swap(fresh, into: URL(fileURLWithPath: path), keeping: old)
        } catch {
            // Your copy is still aside only if putting it back failed too: save it before the folder is cleared.
            if FileManager.default.fileExists(atPath: old.path) {
                keep(old)
                return fail("Couldn't finish swapping in the new copy. Your previous copy is in Updater's backups.")
            }
            if wasRunning { await launch(path) }
            return fail(Self.explain(error, name: name))
        }
        keep(old)
        LSRegisterURL(URL(fileURLWithPath: path) as CFURL, true)
        if wasRunning { await launch(path) }
        return .done("\(name) updated to \(next.version)")
    }

    // MARK: Steps

    /// The default download: https only, no cookies or cache, at most `sizeLimit`.
    public static let download: Fetch = { url, file in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 1800
        configuration.httpAdditionalHeaders = ["User-Agent": "VehlaUpdater/1.0"]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(from: url)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else {
            throw SparkleError("The download failed.")
        }
        // Some servers answer 206 even for the whole file; anything less than the whole file is refused.
        guard Scanner.isWholeBody(status: http.statusCode, contentRange: http.value(forHTTPHeaderField: "Content-Range")) else {
            throw SparkleError("The download failed (the server said \(http.statusCode)).")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? Int64) ?? 0
        guard size > 0, size <= sizeLimit else { throw SparkleError("The download was empty or far too large.") }
        try FileManager.default.moveItem(at: temporary, to: file)
    }

    static func verify(_ file: URL, signature: String, key: Curve25519.Signing.PublicKey) -> Bool {
        guard let bytes = SparkleDownload.signatureBytes(signature),
              let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return false }
        return key.isValidSignature(bytes, for: data)
    }

    /// Opens the download and returns the app in it.
    static func unpack(_ archive: URL, into folder: URL, work: URL, bundleID: String,
                       name: String) async -> Result<URL, SparkleError> {
        let fm = FileManager.default
        do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            return .failure(SparkleError("Couldn't make a temporary folder for the download."))
        }
        let missing = SparkleError("The download doesn't contain \(name).")
        switch ArchiveKind.of(archive) {
        case .zip, .tar:
            let zip = ArchiveKind.of(archive) == .zip
            let result = zip ? await Shell.run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path], timeout: 900)
                             : await Shell.run("/usr/bin/tar", ["-xf", archive.path, "-C", folder.path], timeout: 900)
            guard result.status == 0, !result.timedOut else { return .failure(SparkleError("Couldn't open the download.")) }
            return findApp(in: folder, bundleID: bundleID).map { .success($0) } ?? .failure(missing)
        case .diskImage:
            let mount = work.appendingPathComponent("mount", isDirectory: true)
            try? fm.createDirectory(at: mount, withIntermediateDirectories: true)
            // "yes" accepts a licence agreement, as Sparkle does; nothing is shown in the Finder.
            let attach = await Shell.run("/usr/bin/hdiutil",
                                         ["attach", archive.path, "-mountpoint", mount.path, "-nobrowse", "-noautoopen",
                                          "-noverify", "-readonly"], input: Data("yes\n".utf8), timeout: 300)
            guard attach.status == 0, !attach.timedOut else {
                _ = await Shell.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], timeout: 60)
                return .failure(SparkleError("Couldn't open the disk image."))
            }
            var copied: URL?
            if let inside = findApp(in: mount, bundleID: bundleID) {
                let target = folder.appendingPathComponent(inside.lastPathComponent)
                let copy = await Shell.run("/usr/bin/ditto", [inside.path, target.path], timeout: 900)
                if copy.status == 0, !copy.timedOut { copied = target }
            }
            _ = await Shell.run("/usr/bin/hdiutil", ["detach", mount.path, "-force"], timeout: 60)
            return copied.map { .success($0) } ?? .failure(missing)
        case .installerPackage:
            return .failure(SparkleError("This release is an installer package, which needs your password. Open \(name) to update it."))
        case .unknown:
            return .failure(SparkleError("Updater can't open this kind of download. Open \(name) to update it."))
        }
    }

    /// The app with this bundle identifier, at the top of the folder or one level down. Links are never followed.
    static func findApp(in folder: URL, bundleID: String) -> URL? {
        let fm = FileManager.default
        func children(_ url: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        func matches(_ url: URL) -> Bool {
            url.pathExtension == "app" && read(url.path)?.bundleID == bundleID
        }
        let top = children(folder)
        if let app = top.first(where: matches) { return app }
        for inner in top where inner.pathExtension != "app" && (try? inner.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            if let app = children(inner).first(where: matches) { return app }
        }
        return nil
    }

    /// Moves your copy aside and the new one in; if the second step fails, your copy goes straight back.
    static func swap(_ fresh: URL, into target: URL, keeping old: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: target, to: old)
        do {
            try fm.moveItem(at: fresh, to: target)
        } catch {
            try? fm.moveItem(at: old, to: target)
            throw error
        }
        guard Runner.isApp(target.path) else {
            try? fm.removeItem(at: target)
            try? fm.moveItem(at: old, to: target)
            throw SparkleError("The new copy was incomplete, so your copy was put back.")
        }
    }

    /// The old copy, kept in Updater's backups for `Runner.backupDays`; in the Trash if it can't be kept there.
    func keep(_ old: URL) {
        let fm = FileManager.default
        let folder = backups.appendingPathComponent(Runner.stamp(Date()), isDirectory: true)
        if (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
           (try? fm.moveItem(at: old, to: folder.appendingPathComponent(old.lastPathComponent))) != nil { return }
        try? fm.trashItem(at: old, resultingItemURL: nil)
    }

    /// Waits up to a minute for Sparkle's own installer for this app to finish. False if it is still running.
    func waitForOwnInstaller(_ path: String, bundleID: String) async -> Bool {
        for _ in 0 ..< 120 {
            if Self.ownInstallers(path, bundleID: bundleID).isEmpty { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return Self.ownInstallers(path, bundleID: bundleID).isEmpty
    }

    /// Sparkle's installer processes for this app: run from inside the app, or from Sparkle's folder in its caches.
    static func ownInstallers(_ path: String, bundleID: String) -> [pid_t] {
        let inside = URL(fileURLWithPath: path).resolvingSymlinksInPath().path + "/"
        let caches = NSHomeDirectory() + "/Library/Caches/\(bundleID)/org.sparkle-project.Sparkle/"
        return processPaths().compactMap { pid, executable in
            (executable.hasPrefix(inside) && executable.contains("/Sparkle.framework/")) || executable.hasPrefix(caches) ? pid : nil
        }
    }

    static func processPaths() -> [(pid_t, String)] {
        let needed = proc_listallpids(nil, 0)
        guard needed > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(needed) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(Int(count)).compactMap { pid in
            guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
            return (pid, String(cString: buffer))
        }
    }

    // MARK: Small checks

    /// Read without `Apps.read`'s filter, which leaves out Apple's own apps.
    static func read(_ path: String) -> InstalledApp? {
        guard let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String else { return nil }
        let build = (info["CFBundleVersion"] as? String) ?? ""
        let version = (info["CFBundleShortVersionString"] as? String) ?? build
        return InstalledApp(path: path, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
                            bundleID: bundleID, version: version, build: build,
                            edKey: (info["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Sparkle compares build numbers; without them, the versions.
    static func isNewer(_ next: InstalledApp, than app: InstalledApp) -> Bool {
        if !next.build.isEmpty, !app.build.isEmpty { return Version.isNewer(next.build, than: app.build) }
        return Version.isNewer(next.version, thanVersion: app.version, build: app.build)
    }

    static func sameVersion(_ a: InstalledApp, _ b: InstalledApp) -> Bool {
        a.build == b.build && a.version == b.version
    }

    /// Updater may move the app and write where it is, without a password.
    public static func canReplace(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        return access(path, W_OK) == 0 && access(parent, W_OK) == 0
    }

    static func isHost(_ path: String) -> Bool {
        URL(fileURLWithPath: path).resolvingSymlinksInPath() == Bundle.main.bundleURL.resolvingSymlinksInPath()
    }

    static func explain(_ error: Error, name: String) -> String {
        if let error = error as? SparkleError { return error.message }
        let code = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? (error as NSError).code
        if code == Int(EPERM) || (error as NSError).code == NSFileWriteNoPermissionError {
            return "macOS didn't let Vehla change \(name), so nothing was changed. Allow Vehla under System Settings > Privacy & Security > App Management."
        }
        if code == Int(EACCES) { return "Updater wasn't allowed to change \(name), so nothing was changed." }
        return "Couldn't swap in the new copy, so nothing was changed."
    }
}

public struct SparkleError: Error, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

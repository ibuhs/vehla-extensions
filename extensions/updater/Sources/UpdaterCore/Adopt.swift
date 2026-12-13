import Foundation

/// A Homebrew cask in the online catalogue that installs one of your apps.
public struct Cask: Sendable, Equatable {
    public var token: String
    public var version: String
    public var homepage: URL?
    /// The app updates itself, which also lets Homebrew take it over at any version.
    public var selfUpdates: Bool
    /// The cask names this app's bundle identifier, so it really is the same app and not one that shares its name.
    public var sameApp: Bool
    /// Where the cask puts each app it installs.
    public var targets: [String] = []
    /// It only copies apps and links commands: no installers, scripts or other casks.
    public var plain: Bool = true

    public init(token: String, version: String, homepage: URL?, selfUpdates: Bool, sameApp: Bool,
                targets: [String] = [], plain: Bool = true) {
        self.token = token; self.version = version; self.homepage = homepage; self.selfUpdates = selfUpdates
        self.sameApp = sameApp; self.targets = targets; self.plain = plain
    }
}

/// An app Homebrew could manage from now on.
public struct Adoptable: Codable, Sendable, Equatable, Identifiable {
    public enum Method: String, Codable, Sendable {
        /// `brew install --cask --adopt`: the app on disk is left exactly as it is.
        case adopt
        /// `brew install --cask --force`: the app is replaced by Homebrew's newer copy. Data is not touched.
        case replace
    }
    public var name: String
    public var path: String
    public var token: String
    public var installed: String
    public var latest: String
    public var method: Method
    /// Optional, as in reports saved before they existed.
    public var bundleID: String?
    /// The app keeps itself up to date (the cask says so, or it has its own update feed).
    public var updatesItself: Bool?
    public var id: String { path }
    /// What a "Never adopt" choice is saved under: the app, wherever it is.
    public var ruleKey: String { bundleID ?? path }

    public init(name: String, path: String, token: String, installed: String, latest: String, method: Method,
                bundleID: String? = nil, updatesItself: Bool? = nil) {
        self.name = name; self.path = path; self.token = token; self.installed = installed
        self.latest = latest; self.method = method; self.bundleID = bundleID; self.updatesItself = updatesItself
    }

    /// nil when Homebrew shouldn't take the app over. Every condition is a way it could go wrong:
    /// - the app isn't exactly where Homebrew puts it, so it would install a second copy instead;
    /// - the cask runs installers or scripts, or brings other software with it;
    /// - your copy is newer than Homebrew's (a beta or nightly), so Homebrew would record the wrong version;
    /// - it may not be the same app at all.
    public static func offer(_ cask: Cask, for app: InstalledApp) -> Adoptable? {
        guard !app.fromAppStore, AdoptPolicy.exception(bundleID: app.bundleID, name: app.name) == nil, PackageName.isSafe(cask.token), cask.plain,
              app.path.hasPrefix("/Applications/"), cask.targets.contains(app.path),
              !Version.isNewer(app.version, than: cask.version) else { return nil }
        let sameVersion = Version.clean(cask.version) == Version.clean(app.version)
            || Version.clean(cask.version) == "\(app.version).\(app.build)"
        // Without the identifier, only a plain adopt of the very same version: nothing is replaced, and Homebrew
        // checks the versions itself.
        guard cask.sameApp || (sameVersion && !cask.selfUpdates) else { return nil }
        let method: Method
        if cask.selfUpdates {
            method = .adopt
        } else if sameVersion {
            method = .adopt
        } else if Version.isNewer(cask.version, thanVersion: app.version, build: app.build),
                  Version.sameScheme(cask.version, app.version) {
            method = .replace
        } else {
            return nil
        }
        return Adoptable(name: app.name, path: app.path, token: cask.token, installed: app.version,
                         latest: Version.clean(cask.version), method: method, bundleID: app.bundleID,
                         updatesItself: cask.selfUpdates || app.feed != nil || app.electronConfig != nil)
    }

    public var action: UpdateAction { method == .adopt ? .brewAdopt(token: token) : .brewReplace(token: token) }

    public var asUpdate: Update {
        Update(name: name, installed: installed, latest: latest, source: .caskIndex, action: action, appPath: path,
               bundleID: bundleID)
    }
}

/// The exact commands Updater runs.
public enum BrewCommand {
    public static func arguments(_ action: UpdateAction) -> [String]? {
        switch action {
        case .brewUpgrade(let name, let cask): return ["upgrade", cask ? "--cask" : "--formula", name]
        case .brewAdopt(let token): return ["install", "--cask", "--adopt", token]
        case .brewReplace(let token): return ["install", "--cask", "--force", token]
        case .npmInstall, .openApp, .openURL, .sparkleInstall: return nil
        }
    }
}

/// Why something didn't update, in words, and the command to finish it by hand.
public struct Failure: Equatable, Sendable {
    public let update: Update
    public let message: String
    public let command: String
    public init(update: Update, message: String, command: String) {
        self.update = update; self.message = message; self.command = command
    }
}

public enum JobResult: Equatable, Sendable {
    case done(String)
    case failed(Failure)
}

/// Carries out one update. Before Homebrew replaces an app, the app is copied aside, and put back if anything goes
/// wrong, so a failed update never leaves you without the app.
public struct Runner: Sendable {
    public typealias Run = @Sendable (_ tool: String, _ arguments: [String], _ environment: [String: String],
                                      _ timeout: TimeInterval) async -> CommandResult
    let run: Run
    let brew: String?
    let npm: String?
    let backups: URL
    let isRunning: @Sendable (String) async -> Bool
    let sparkle: SparkleInstaller

    /// - Parameters:
    ///   - quit: asks an app to quit, as ⌘Q would, and says whether it did.
    ///   - launch: opens an app again after it was updated.
    public init(brew: String?, npm: String?, backups: URL, isRunning: @escaping @Sendable (String) async -> Bool,
                quit: @escaping @Sendable (String) async -> Bool = { _ in false },
                launch: @escaping @Sendable (String) async -> Void = { _ in },
                run: @escaping Run = { await Shell.run($0, $1, environment: $2, timeout: $3) }) {
        self.brew = brew; self.npm = npm; self.backups = backups; self.isRunning = isRunning; self.run = run
        sparkle = SparkleInstaller(backups: backups, isRunning: isRunning, quit: quit, launch: launch)
    }

    public static let backupDays = 7

    public func perform(_ update: Update) async -> JobResult {
        let tool: String?, arguments: [String], program: String
        switch update.action {
        case .npmInstall(let name):
            guard PackageName.isSafe(name) else { return fail(update, "That package name isn't valid.", "") }
            tool = npm; program = "npm"; arguments = ["install", "--global", "\(name)@latest"]
        case .brewUpgrade, .brewAdopt, .brewReplace:
            guard let brewArguments = BrewCommand.arguments(update.action), let name = brewArguments.last,
                  PackageName.isSafe(name) else { return fail(update, "That package name isn't valid.", "") }
            tool = brew; program = "brew"; arguments = brewArguments
        case .sparkleInstall(let path, let download):
            return await sparkle.install(update, path: path, download: download)
        case .openApp, .openURL:
            return fail(update, "That isn't something Updater installs.", "")
        }
        let command = ([program] + arguments).joined(separator: " ")
        guard let tool else {
            return fail(update, program == "npm" ? "npm wasn't found." : "Homebrew wasn't found.", command)
        }

        var backup: URL?
        if case .brewReplace = update.action {
            guard let path = update.appPath, Self.isApp(path) else {
                return fail(update, "The app isn't where it was. Check for updates again.", command)
            }
            if await isRunning(path) { return fail(update, "Quit \(update.name) first, then try again.", command) }
            do { backup = try makeBackup(of: path) } catch {
                return fail(update, "Couldn't save a copy of \(update.name) first, so nothing was changed.", command)
            }
        }

        let result = await run(tool, arguments, ["HOMEBREW_NO_AUTO_UPDATE": "1", "NONINTERACTIVE": "1"], 1500)
        let succeeded = result.status == 0 && !result.timedOut

        if let backup, let path = update.appPath {
            // Whatever Homebrew reported, an app that isn't whole any more is put back.
            if !succeeded || !Self.isApp(path) {
                let restored = restore(backup, to: path)
                let reason = succeeded ? "The new copy was incomplete." : Self.explain(result)
                return fail(update, restored ? "\(reason) Your previous copy was put back."
                                             : "\(reason) A copy of the old app is in Updater's backups.", command)
            }
        }
        guard succeeded else { return fail(update, Self.explain(result), command) }

        switch update.action {
        case .brewAdopt: return .done("\(update.name) is now managed by Homebrew")
        case .brewReplace: return .done("\(update.name) updated; the old copy is kept for \(Self.backupDays) days")
        default: return .done("\(update.name) updated")
        }
    }

    private func fail(_ update: Update, _ message: String, _ command: String) -> JobResult {
        .failed(Failure(update: update, message: message, command: command))
    }

    static func isApp(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return path.hasSuffix(".app") && FileManager.default.fileExists(atPath: path, isDirectory: &directory)
            && directory.boolValue && FileManager.default.fileExists(atPath: path + "/Contents/Info.plist")
    }

    /// A copy-on-write clone where the disk supports it, so it takes no time and no space until the original changes.
    func makeBackup(of path: String) throws -> URL {
        let folder = backups.appendingPathComponent(Self.stamp(Date()), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent((path as NSString).lastPathComponent)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
        return copy
    }

    func restore(_ backup: URL, to path: String) -> Bool {
        let fm = FileManager.default, target = URL(fileURLWithPath: path)
        if fm.fileExists(atPath: path) {
            guard (try? fm.trashItem(at: target, resultingItemURL: nil)) != nil else { return false }
        }
        if (try? fm.moveItem(at: backup, to: target)) != nil { return true }
        return (try? fm.copyItem(at: backup, to: target)) != nil
    }

    /// Removes backups older than `backupDays`.
    public func pruneBackups(now: Date = Date()) {
        let fm = FileManager.default
        for folder in (try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? [] {
            guard let date = Self.date(folder.lastPathComponent),
                  now.timeIntervalSince(date) > Double(Self.backupDays) * 86_400 else { continue }
            try? fm.removeItem(at: folder)
        }
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss-SSS"
        return f.string(from: date)
    }

    static func date(_ stamp: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss-SSS"
        return f.date(from: stamp)
    }

    /// What went wrong, in plain words, from what the tool printed.
    public static func explain(_ result: CommandResult) -> String {
        if result.timedOut { return "It took too long and was stopped." }
        let text = result.errors
        let lower = text.lowercased()
        if lower.contains("a terminal is required") || lower.contains("sudo:") || lower.contains("password") {
            return "It needs your administrator password. Copy the command and run it in Terminal."
        }
        if lower.contains("app management") || lower.contains("operation not permitted") {
            return "macOS didn't let Vehla change the app. Allow Vehla under System Settings > Privacy & Security > App Management."
        }
        if lower.contains("different from the one being installed") || lower.contains("bundle version") {
            return "Your copy isn't the exact version Homebrew has, so it can't be adopted as it is."
        }
        if lower.contains("could not resolve host") || lower.contains("failed to download") || lower.contains("curl:") {
            return "The download failed. Check your connection and try again."
        }
        if lower.contains("eacces") || lower.contains("permission denied") {
            return "It wasn't allowed to write where it installs. Copy the command and run it in Terminal."
        }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let line = lines.first { $0.hasPrefix("Error:") || $0.hasPrefix("npm error") || $0.hasPrefix("npm ERR!") } ?? lines.last
        guard let line else { return "It stopped without saying why (exit \(result.status))." }
        let trimmed = line.replacingOccurrences(of: "Error: ", with: "")
        return trimmed.count > 160 ? String(trimmed.prefix(159)) + "…" : trimmed
    }
}

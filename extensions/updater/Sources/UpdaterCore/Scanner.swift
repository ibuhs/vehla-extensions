import Foundation

public struct ScanReport: Codable, Sendable {
    public var updates: [Update] = []
    public var date = Date()
    public var appCount = 0
    /// Apps no source could say anything about.
    public var unknown: [String] = []
    /// A source that couldn't be checked at all, in words.
    public var problems: [String] = []
    /// Apps Homebrew could manage. Optional so a report saved before this existed still reads.
    public var adoptable: [Adoptable]?
    /// Apps Homebrew already manages.
    public var managedByHomebrew: Int?
    public init() {}
}

public struct ScanOptions: Codable, Equatable, Sendable {
    public var homebrew = true
    public var npm = true
    public var appStore = true
    /// The apps' own update feeds and the Homebrew catalogue.
    public var online = true
    public init() {}
}

private enum AppOutcome: Sendable {
    case update(Update), current, unknown(String)
}

private struct AppResult: Sendable {
    let outcome: AppOutcome
    let adoptable: Adoptable?
}

/// Checks every source. Nothing here is tied to the main thread.
public struct Scanner: Sendable {
    private let session: URLSession
    private static let sizeLimit = 12 << 20

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 45
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "VehlaUpdater/1.0"]
        session = URLSession(configuration: configuration)
    }

    /// - Parameter refreshHomebrew: run `brew update` first, so Homebrew knows about recent releases.
    public func scan(_ options: ScanOptions, refreshHomebrew: Bool = true,
                     progress: @escaping @Sendable (String) -> Void = { _ in }) async -> ScanReport {
        var report = ScanReport()
        var found: [Update] = []
        var caskApps: [String: String] = [:]
        defer { session.finishTasksAndInvalidate() }
        let apps = Apps.installed()
        report.appCount = apps.count
        var installedCasks = Set<String>()

        if options.homebrew, let brew = Tools.brew {
            progress("Homebrew")
            if refreshHomebrew { _ = await Shell.run(brew, ["update", "--quiet"], timeout: 180) }
            let quiet = ["HOMEBREW_NO_AUTO_UPDATE": "1"]
            let outdated = await Shell.run(brew, ["outdated", "--json=v2"], environment: quiet)
            if outdated.output.isEmpty && outdated.status != 0 { report.problems.append("Homebrew couldn't be checked") }
            found += Parsers.brewOutdated(outdated.output)
            let installed = await Shell.run(brew, ["info", "--json=v2", "--installed", "--cask"], environment: quiet)
            caskApps = Self.caskApps(installed.output, apps: apps)
            installedCasks = Self.caskTokens(installed.output)
        }

        if options.npm, let npm = Tools.npm {
            progress("npm")
            // npm exits with 1 when something is outdated.
            let result = await Shell.run(npm, ["outdated", "--global", "--json"])
            if result.status > 1 { report.problems.append("npm couldn't be checked") }
            found += Parsers.npmOutdated(result.output)
        }

        progress("\(apps.count) apps")
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let systemVersion = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        let managed = Set(caskApps.values)
        let hasBrew = options.homebrew && Tools.brew != nil
        let casks = installedCasks
        let outcomes = await withTaskGroup(of: AppResult.self) { group -> [AppResult] in
            var results: [AppResult] = []
            var next = 0
            // A handful at a time: quick enough without opening dozens of connections.
            func add() {
                guard next < apps.count, !Task.isCancelled else { return }
                let app = apps[next]
                next += 1
                group.addTask {
                    await check(app, options: options, system: systemVersion, brewManaged: managed.contains(app.path),
                                hasBrew: hasBrew, installedCasks: casks)
                }
            }
            for _ in 0..<6 { add() }
            while let result = await group.next() { results.append(result); add() }
            return results
        }
        report.managedByHomebrew = managed.count
        report.adoptable = outcomes.compactMap(\.adoptable)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for outcome in outcomes.map(\.outcome) {
            switch outcome {
            case .update(let update): found.append(update)
            case .unknown(let name): report.unknown.append(name)
            case .current: break
            }
        }
        report.unknown.sort()
        report.updates = Results.merge(found, caskApps: caskApps)
        report.date = Date()
        return report
    }

    /// Cask name to the application it installed.
    static func caskApps(_ data: Data, apps: [InstalledApp]) -> [String: String] {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let casks = object["casks"] as? [[String: Any]] else { return [:] }
        let paths = Set(apps.map(\.path))
        var byFile: [String: String] = [:]
        for app in apps { byFile[(app.path as NSString).lastPathComponent] = app.path }
        var result: [String: String] = [:]
        for cask in casks {
            guard let token = cask["token"] as? String else { continue }
            for target in Parsers.appTargets(cask["artifacts"] as? [[String: Any]] ?? []) {
                if paths.contains(target) { result[token] = target }
                else if let path = byFile[(target as NSString).lastPathComponent] { result[token] = path }
            }
        }
        return result
    }

    static func caskTokens(_ data: Data) -> Set<String> {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let casks = object["casks"] as? [[String: Any]] else { return [] }
        return Set(casks.compactMap { $0["token"] as? String })
    }

    // MARK: One application

    private func check(_ app: InstalledApp, options: ScanOptions, system: String, brewManaged: Bool,
                       hasBrew: Bool, installedCasks: Set<String>) async -> AppResult {
        if app.fromAppStore {
            guard options.appStore else { return AppResult(outcome: .current, adoptable: nil) }
            return AppResult(outcome: await appStore(app), adoptable: nil)
        }
        let cask = options.online ? await catalogue(app) : nil
        let adoptable = hasBrew && !brewManaged
            ? cask.flatMap { installedCasks.contains($0.token) ? nil : Adoptable.offer($0, for: app) } : nil
        return AppResult(outcome: await outcome(app, cask: cask, options: options, system: system, brewManaged: brewManaged),
                         adoptable: adoptable)
    }

    private func catalogue(_ app: InstalledApp) async -> Cask? {
        let file = (app.path as NSString).lastPathComponent
        for token in Parsers.caskTokens(for: app.name) {
            guard let url = URL(string: "https://formulae.brew.sh/api/cask/\(token).json"), let data = await get(url),
                  let cask = Parsers.cask(data, token: token, appFileName: file, bundleID: app.bundleID) else { continue }
            return cask
        }
        return nil
    }

    private func outcome(_ app: InstalledApp, cask: Cask?, options: ScanOptions, system: String,
                         brewManaged: Bool) async -> AppOutcome {
        // Homebrew has already reported on what it installed; only the app's own feed can add to that.
        let fallback: AppOutcome = brewManaged ? .current : .unknown(app.name)
        guard options.online else { return fallback }
        if let feed = app.feed, let data = await get(feed), let item = Appcast.newest(in: data, systemVersion: system) {
            guard Appcast.isUpdate(item, for: app) else { return .current }
            return .update(Update(name: app.name, installed: app.version, latest: item.display, source: .sparkle,
                                  action: .openApp(path: app.path), appPath: app.path, notes: item.notes, critical: item.critical))
        }
        if let config = app.electronConfig, let feed = Parsers.electronFeed(config), let hit = await electron(feed) {
            guard Version.isNewer(hit.version, thanVersion: app.version, build: app.build) else { return .current }
            return .update(Update(name: app.name, installed: app.version, latest: hit.version, source: .electron,
                                  action: .openApp(path: app.path), appPath: app.path, notes: hit.notes))
        }
        // `brew outdated` leaves out apps that update themselves, so those are still looked at here once adopted.
        guard let cask, !brewManaged || cask.selfUpdates else { return fallback }
        guard Version.isNewer(cask.version, thanVersion: app.version, build: app.build),
              let action = Self.caskAction(selfUpdates: cask.selfUpdates, homepage: cask.homepage, path: app.path)
        else { return .current }
        return .update(Update(name: app.name, installed: app.version, latest: cask.version, source: .caskIndex,
                              action: action, appPath: app.path, notes: cask.homepage))
    }

    /// An app that updates itself is opened so it can; for the rest, the developer's page has the download.
    static func caskAction(selfUpdates: Bool, homepage: URL?, path: String) -> UpdateAction? {
        selfUpdates ? .openApp(path: path) : homepage.map(UpdateAction.openURL)
    }

    private func appStore(_ app: InstalledApp) async -> AppOutcome {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [
            URLQueryItem(name: "bundleId", value: app.bundleID),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier.lowercased() ?? "us"),
            URLQueryItem(name: "entity", value: "macSoftware"),
        ]
        guard let url = components.url, let data = await get(url), let hit = Parsers.appStore(data) else { return .unknown(app.name) }
        guard Version.isNewer(hit.version, thanVersion: app.version, build: app.build),
              let store = URL(string: "macappstore://apps.apple.com/app/id\(hit.trackID)") else { return .current }
        return .update(Update(name: app.name, installed: app.version, latest: hit.version, source: .appStore,
                              action: .openURL(store), appPath: app.path))
    }

    private func electron(_ feed: ElectronFeed) async -> (version: String, notes: URL?)? {
        switch feed {
        case .github(let owner, let repo):
            guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest"),
                  let data = await get(url), let release = Parsers.githubRelease(data) else { return nil }
            return (release.version, release.page)
        case .generic(let url):
            guard let data = await get(url), let version = Parsers.yamlVersion(String(decoding: data, as: UTF8.self)) else { return nil }
            return (version, nil)
        }
    }

    /// Reads at most `sizeLimit`, and only over HTTPS all the way (a redirect to plain HTTP is refused).
    private func get(_ url: URL) async -> Data? {
        guard url.scheme == "https", !Task.isCancelled,
              let (bytes, response) = try? await session.bytes(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https",
              http.expectedContentLength <= Int64(Self.sizeLimit) else { return nil }
        var data = Data()
        do {
            for try await chunk in bytes {
                data.append(chunk)
                if data.count > Self.sizeLimit { bytes.task.cancel(); return nil }
            }
        } catch {
            return nil
        }
        return data
    }
}

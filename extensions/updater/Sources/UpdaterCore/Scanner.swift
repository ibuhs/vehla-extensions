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
    /// The unknown apps, with what is needed to add a source for one. Optional, as above.
    public var unknownApps: [AppRef]?
    /// Apps with an update feed of their own, which can be asked for betas. Optional, as above.
    public var feedApps: [AppRef]?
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
    case update(Update), current, unknown
}

/// What checking one app found.
public struct AppResult: Sendable {
    fileprivate let outcome: AppOutcome
    public let app: InstalledApp
    public let adoptable: Adoptable?
    /// Something that went wrong with this app's sources, in words.
    public let problem: String?
    /// The app has an update feed that can carry betas.
    public let hasFeed: Bool

    public var update: Update? { if case .update(let update) = outcome { return update }; return nil }
    public var isUnknown: Bool { if case .unknown = outcome { return true }; return false }
}

/// What a source added by hand gave when it was tried.
public enum SourceTest: Equatable, Sendable {
    case works(latest: String)
    case failed(String)
}

/// What Homebrew says about this Mac. `outdated` is nil when Homebrew couldn't be asked.
private struct HomebrewState: Sendable {
    var outdated: [Update]?
    var caskApps: [String: String] = [:]
    var installedCasks: Set<String> = []
}

/// Checks every source. Nothing here is tied to the main thread. Use each Scanner for one job.
public struct Scanner: Sendable {
    private let session: URLSession
    private static let sizeLimit = 12 << 20
    private static var systemVersion: String {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
    }

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 45
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "VehlaUpdater/1.0"]
        session = URLSession(configuration: configuration)
    }

    /// - Parameter refreshHomebrew: run `brew update` first, so Homebrew knows about recent releases.
    public func scan(_ options: ScanOptions, rules: AppRules = AppRules(), refreshHomebrew: Bool = true,
                     progress: @escaping @Sendable (String) -> Void = { _ in }) async -> ScanReport {
        var report = ScanReport()
        var found: [Update] = []
        defer { session.finishTasksAndInvalidate() }
        let apps = Apps.installed()
        report.appCount = apps.count

        if options.homebrew, Tools.brew != nil { progress("Homebrew") }
        let brew = await homebrew(options, apps: apps, refresh: refreshHomebrew)
        if options.homebrew, Tools.brew != nil, brew.outdated == nil { report.problems.append("Homebrew couldn't be checked") }
        found += brew.outdated ?? []

        if options.npm, Tools.npm != nil { progress("npm") }
        let npm = await npmOutdated(options)
        if options.npm, Tools.npm != nil, npm == nil { report.problems.append("npm couldn't be checked") }
        found += npm ?? []

        progress("\(apps.count) apps")
        let system = Self.systemVersion
        let managed = Set(brew.caskApps.values)
        let hasBrew = options.homebrew && Tools.brew != nil
        let casks = brew.installedCasks
        let outcomes = await withTaskGroup(of: AppResult.self) { group -> [AppResult] in
            var results: [AppResult] = []
            var next = 0
            // A handful at a time: quick enough without opening dozens of connections.
            func add() {
                guard next < apps.count, !Task.isCancelled else { return }
                let app = apps[next]
                next += 1
                group.addTask {
                    await check(app, options: options, rules: rules, system: system,
                                brewManaged: managed.contains(app.path), hasBrew: hasBrew, installedCasks: casks)
                }
            }
            for _ in 0..<6 { add() }
            while let result = await group.next() { results.append(result); add() }
            return results
        }
        report.managedByHomebrew = managed.count
        report.adoptable = outcomes.compactMap(\.adoptable)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        report.problems += outcomes.compactMap(\.problem).sorted()
        report.feedApps = outcomes.filter(\.hasFeed).map(\.app.ref).sorted(by: Self.byName)
        report.unknownApps = outcomes.filter(\.isUnknown).map(\.app.ref).sorted(by: Self.byName)
        report.unknown = report.unknownApps?.map(\.name) ?? []
        found += outcomes.compactMap(\.update)
        report.updates = Results.merge(found, caskApps: brew.caskApps)
        report.date = Date()
        return report
    }

    /// Homebrew and npm again, without `brew update` or going online, plus a fresh look at the version of every
    /// app with an update listed. Anything that couldn't be checked keeps what the last report said.
    public func quick(_ options: ScanOptions, previous: ScanReport) async -> ScanReport {
        defer { session.finishTasksAndInvalidate() }
        let apps = Apps.installed()
        let byPath = Dictionary(apps.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let brew = await homebrew(options, apps: apps, refresh: false)
        let npm = await npmOutdated(options)
        var report = previous
        report.updates = Results.refresh(previous.updates, brew: options.homebrew ? brew.outdated : [],
                                         npm: options.npm ? npm : [], caskApps: brew.caskApps) { byPath[$0] }
        if brew.outdated != nil {
            let managed = Set(brew.caskApps.values)
            report.managedByHomebrew = managed.count
            report.adoptable = previous.adoptable?.filter { item in
                // Adopted elsewhere, removed, or changed since: the next full check looks at it again.
                guard !managed.contains(item.path), let app = byPath[item.path] else { return false }
                return app.version == item.installed
            }
        }
        report.appCount = apps.count
        return report
    }

    /// One app again, for instance after you asked for its betas or added a source for it.
    public func single(_ path: String, options: ScanOptions, rules: AppRules) async -> AppResult? {
        defer { session.finishTasksAndInvalidate() }
        guard let app = Apps.read(path) else { return nil }
        let brew = await homebrew(options, apps: [app], refresh: false, outdated: false)
        return await check(app, options: options, rules: rules, system: Self.systemVersion,
                           brewManaged: brew.caskApps.values.contains(app.path),
                           hasBrew: options.homebrew && Tools.brew != nil, installedCasks: brew.installedCasks)
    }

    /// Tries a source before it is saved, so one that can never work is refused straight away.
    public func test(_ source: ManualSource, for app: InstalledApp) async -> SourceTest {
        defer { session.finishTasksAndInvalidate() }
        switch source {
        case .appcast(let url):
            guard let data = await get(url) else { return .failed("Couldn't download that feed. Check the address.") }
            guard let item = Appcast.newest(in: data, systemVersion: Self.systemVersion, includeBetas: true) else {
                return .failed("That address isn't a Sparkle update feed.")
            }
            let stable = Appcast.newest(in: data, systemVersion: Self.systemVersion)
            return .works(latest: (stable ?? item).display)
        case .github(let owner, let repo):
            guard let url = Self.githubReleasesURL(owner, repo), let data = await get(url) else {
                return .failed("Couldn't find \(owner)/\(repo) on GitHub.")
            }
            guard let release = Parsers.githubReleases(data, includeBetas: false)
                    ?? Parsers.githubReleases(data, includeBetas: true) else {
                return .failed("\(owner)/\(repo) has no releases.")
            }
            return .works(latest: release.version)
        case .cask(let token):
            guard let cask = await catalogue(app, tokens: [token]) else {
                return .failed("Homebrew has no cask \"\(token)\" that installs \(app.name).")
            }
            return .works(latest: cask.version)
        }
    }

    private static func byName(_ a: AppRef, _ b: AppRef) -> Bool {
        a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }

    private func homebrew(_ options: ScanOptions, apps: [InstalledApp], refresh: Bool,
                          outdated: Bool = true) async -> HomebrewState {
        var state = HomebrewState()
        guard options.homebrew, let brew = Tools.brew else { return state }
        if refresh { _ = await Shell.run(brew, ["update", "--quiet"], timeout: 180) }
        let quiet = ["HOMEBREW_NO_AUTO_UPDATE": "1"]
        if outdated {
            let result = await Shell.run(brew, ["outdated", "--json=v2"], environment: quiet)
            state.outdated = Parsers.brewOutdatedChecked(result.output)
        }
        let installed = await Shell.run(brew, ["info", "--json=v2", "--installed", "--cask"], environment: quiet)
        state.caskApps = Self.caskApps(installed.output, apps: apps)
        state.installedCasks = Self.caskTokens(installed.output)
        return state
    }

    /// nil when npm couldn't be asked. npm exits with 1 when something is outdated.
    private func npmOutdated(_ options: ScanOptions) async -> [Update]? {
        guard options.npm, let npm = Tools.npm else { return [] }
        let result = await Shell.run(npm, ["outdated", "--global", "--json"])
        guard result.status <= 1, !result.timedOut else { return nil }
        return Parsers.npmOutdated(result.output)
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

    private func check(_ app: InstalledApp, options: ScanOptions, rules: AppRules, system: String, brewManaged: Bool,
                       hasBrew: Bool, installedCasks: Set<String>) async -> AppResult {
        if app.fromAppStore {
            guard options.appStore else { return AppResult(outcome: .current, app: app, adoptable: nil, problem: nil, hasFeed: false) }
            return AppResult(outcome: await appStore(app), app: app, adoptable: nil, problem: nil, hasFeed: false)
        }
        let betas = rules.includesBetas(bundleID: app.bundleID, installed: app.version, build: app.build)
        let manual = rules.sources[app.bundleID]
        var problem: String?
        var tokens = Parsers.caskTokens(for: app.name)
        if case .cask(let token) = manual { tokens = [token] + tokens.filter { $0 != token } }
        let cask = options.online ? await catalogue(app, tokens: tokens) : nil
        if case .cask(let token) = manual, options.online, cask?.token != token {
            problem = "\(app.name): the cask \"\(token)\" couldn't be read"
        }
        let adoptable = hasBrew && !brewManaged
            ? cask.flatMap { installedCasks.contains($0.token) ? nil : Adoptable.offer($0, for: app) } : nil
        var hasFeed = app.feed != nil || app.electronConfig.flatMap(Parsers.electronFeed).map {
            if case .github = $0 { return true }; return false
        } == true
        if let manual, manual.isFeed {
            hasFeed = true
            if options.online {
                if let outcome = await manualOutcome(manual, app: app, betas: betas, system: system) {
                    return AppResult(outcome: outcome, app: app, adoptable: adoptable, problem: nil, hasFeed: true)
                }
                problem = "\(app.name): its added source couldn't be read"
            }
        }
        let outcome = await outcome(app, cask: cask, options: options, system: system, brewManaged: brewManaged, betas: betas)
        return AppResult(outcome: outcome, app: app, adoptable: adoptable, problem: problem, hasFeed: hasFeed)
    }

    private func catalogue(_ app: InstalledApp, tokens: [String]) async -> Cask? {
        let file = (app.path as NSString).lastPathComponent
        for token in tokens where PackageName.isSafe(token) {
            guard let url = URL(string: "https://formulae.brew.sh/api/cask/\(token).json"), let data = await get(url),
                  let cask = Parsers.cask(data, token: token, appFileName: file, bundleID: app.bundleID) else { continue }
            return cask
        }
        return nil
    }

    /// nil when the source couldn't be read, so the usual sources are tried instead.
    private func manualOutcome(_ source: ManualSource, app: InstalledApp, betas: Bool, system: String) async -> AppOutcome? {
        switch source {
        case .appcast(let url):
            guard let data = await get(url), let item = Appcast.newest(in: data, systemVersion: system, includeBetas: betas)
            else { return nil }
            return sparkle(item, app: app)
        case .github(let owner, let repo):
            guard let url = Self.githubReleasesURL(owner, repo), let data = await get(url),
                  let release = Parsers.githubReleases(data, includeBetas: betas) else { return nil }
            guard Version.isNewer(release.version, thanVersion: app.version, build: app.build) else { return .current }
            return .update(Update(name: app.name, installed: app.version, latest: release.version, source: .github,
                                  action: release.page.map(UpdateAction.openURL) ?? .openApp(path: app.path),
                                  appPath: app.path, notes: release.page, bundleID: app.bundleID, beta: release.beta))
        case .cask:
            return nil
        }
    }

    private func sparkle(_ item: AppcastItem, app: InstalledApp) -> AppOutcome {
        guard Appcast.isUpdate(item, for: app) else { return .current }
        return .update(Update(name: app.name, installed: app.version, latest: item.display, source: .sparkle,
                              action: Self.sparkleAction(item, app: app), appPath: app.path, notes: item.notes,
                              critical: item.critical, bundleID: app.bundleID, beta: item.isBeta))
    }

    /// Installed here when the release is signed with the key the app carries and Updater can write where the app
    /// is; otherwise the app is opened so its own updater can do it.
    /// An app not signed by a registered developer stays with its own updater: a new copy couldn't be checked.
    static func sparkleAction(_ item: AppcastItem, app: InstalledApp,
                              team: (String) -> String? = CodeSigning.teamID) -> UpdateAction {
        guard !app.fromAppStore, let download = Appcast.installable(item, for: app), SparkleInstaller.canReplace(app.path),
              team(app.path) != nil
        else { return .openApp(path: app.path) }
        return .sparkleInstall(path: app.path, download: download)
    }

    static func githubReleasesURL(_ owner: String, _ repo: String) -> URL? {
        guard ManualSource.isGitHubName(owner), ManualSource.isGitHubName(repo) else { return nil }
        return URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases?per_page=20")
    }

    private func outcome(_ app: InstalledApp, cask: Cask?, options: ScanOptions, system: String,
                         brewManaged: Bool, betas: Bool) async -> AppOutcome {
        // Homebrew has already reported on what it installed; only the app's own feed can add to that.
        let fallback: AppOutcome = brewManaged ? .current : .unknown
        guard options.online else { return fallback }
        if let feed = app.feed, let data = await get(feed),
           let item = Appcast.newest(in: data, systemVersion: system, includeBetas: betas) {
            return sparkle(item, app: app)
        }
        if let config = app.electronConfig, let feed = Parsers.electronFeed(config), let hit = await electron(feed, betas: betas) {
            guard Version.isNewer(hit.version, thanVersion: app.version, build: app.build) else { return .current }
            return .update(Update(name: app.name, installed: app.version, latest: hit.version, source: .electron,
                                  action: .openApp(path: app.path), appPath: app.path, notes: hit.notes,
                                  bundleID: app.bundleID, beta: hit.beta))
        }
        // `brew outdated` leaves out apps that update themselves, so those are still looked at here once adopted.
        guard let cask, !brewManaged || cask.selfUpdates else { return fallback }
        guard Version.isNewer(cask.version, thanVersion: app.version, build: app.build),
              let action = Self.caskAction(selfUpdates: cask.selfUpdates, homepage: cask.homepage, path: app.path)
        else { return .current }
        return .update(Update(name: app.name, installed: app.version, latest: cask.version, source: .caskIndex,
                              action: action, appPath: app.path, notes: cask.homepage, bundleID: app.bundleID))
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
        guard let url = components.url, let data = await get(url), let hit = Parsers.appStore(data) else { return .unknown }
        guard Version.isNewer(hit.version, thanVersion: app.version, build: app.build),
              let store = URL(string: "macappstore://apps.apple.com/app/id\(hit.trackID)") else { return .current }
        return .update(Update(name: app.name, installed: app.version, latest: hit.version, source: .appStore,
                              action: .openURL(store), appPath: app.path, bundleID: app.bundleID))
    }

    private func electron(_ feed: ElectronFeed, betas: Bool) async -> (version: String, notes: URL?, beta: Bool)? {
        switch feed {
        case .github(let owner, let repo):
            if betas {
                guard let url = Self.githubReleasesURL(owner, repo), let data = await get(url),
                      let release = Parsers.githubReleases(data, includeBetas: true) else { return nil }
                return (release.version, release.page, release.beta)
            }
            guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest"),
                  let data = await get(url), let release = Parsers.githubRelease(data) else { return nil }
            return (release.version, release.page, false)
        case .generic(let url):
            guard let data = await get(url), let version = Parsers.yamlVersion(String(decoding: data, as: UTF8.self)) else { return nil }
            return (version, nil, Version.isPrerelease(version))
        }
    }

    /// A plain 200, or a 206 that still holds the whole file ("bytes 0-130910/130911"): some servers answer every
    /// request that way. Any other part of a file is refused.
    static func isWholeBody(status: Int, contentRange: String?) -> Bool {
        if status == 200 { return true }
        guard status == 206, let range = contentRange?.trimmingCharacters(in: .whitespaces).lowercased(),
              range.hasPrefix("bytes 0-") else { return false }
        let parts = range.dropFirst("bytes 0-".count).split(separator: "/")
        guard parts.count == 2, let end = Int(parts[0]), let total = Int(parts[1]) else { return false }
        return end + 1 == total
    }

    /// Reads at most `sizeLimit`, and only over HTTPS all the way (a redirect to plain HTTP is refused).
    private func get(_ url: URL) async -> Data? {
        guard url.scheme == "https", !Task.isCancelled,
              let (bytes, response) = try? await session.bytes(from: url),
              let http = response as? HTTPURLResponse,
              Self.isWholeBody(status: http.statusCode, contentRange: http.value(forHTTPHeaderField: "Content-Range")),
              http.url?.scheme == "https",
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

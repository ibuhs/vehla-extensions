import Foundation

public enum UpdateSource: String, Codable, Sendable, CaseIterable {
    case brewFormula, brewCask, npm, appStore, sparkle, electron, caskIndex, github

    public var label: String {
        switch self {
        case .brewFormula: return "Brew"
        case .brewCask: return "Cask"
        case .npm: return "npm"
        case .appStore: return "App Store"
        case .sparkle: return "App feed"
        case .electron: return "Release feed"
        case .caskIndex: return "Web"
        case .github: return "GitHub"
        }
    }
}

/// What pressing the button does.
public enum UpdateAction: Codable, Sendable, Equatable {
    case brewUpgrade(name: String, cask: Bool)
    case npmInstall(name: String)
    case brewAdopt(token: String)
    case brewReplace(token: String)
    /// The app updates itself once it is running.
    case openApp(path: String)
    case openURL(URL)
    /// Updater downloads the release from the app's own feed, checks it, and swaps it in.
    case sparkleInstall(path: String, download: SparkleDownload)

    public var title: String {
        switch self {
        case .brewUpgrade, .npmInstall, .sparkleInstall: return "Update"
        case .brewAdopt: return "Adopt"
        case .brewReplace: return "Brew update"
        case .openApp: return "Open app"
        case .openURL(let url): return url.scheme == "macappstore" ? "App Store" : "Download"
        }
    }
}

public struct Update: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var installed: String
    public var latest: String
    public var source: UpdateSource
    public var action: UpdateAction
    public var appPath: String?
    public var notes: URL?
    /// The developer marked this release as important.
    public var critical: Bool
    /// The app's bundle identifier, for choices that follow the app wherever it is. Optional: older saves lack it.
    public var bundleID: String?
    /// The release came from a beta channel. Optional: older saves lack it.
    public var beta: Bool?

    public init(name: String, installed: String, latest: String, source: UpdateSource, action: UpdateAction,
                appPath: String? = nil, notes: URL? = nil, critical: Bool = false, bundleID: String? = nil,
                beta: Bool? = nil) {
        self.name = name; self.installed = installed; self.latest = latest; self.source = source
        self.action = action; self.appPath = appPath; self.notes = notes; self.critical = critical
        self.bundleID = bundleID; self.beta = beta
    }

    public var id: String { appPath ?? "\(source.rawValue):\(name)" }

    /// A test release, from a beta channel or numbered like one.
    public var isBeta: Bool { beta == true || Version.isPrerelease(latest) }

    /// Updater installs it here, in one click: with Homebrew, npm, or the app's own signed download.
    public var isOneClick: Bool {
        switch action {
        case .brewUpgrade, .npmInstall, .sparkleInstall: return true
        // Taking an app over is asked for one app at a time, never as part of "update all".
        case .brewAdopt, .brewReplace, .openApp, .openURL: return false
        }
    }
}

/// An app, as lists in settings show it.
public struct AppRef: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    public var bundleID: String
    public var path: String
    public var id: String { path }
    public init(name: String, bundleID: String, path: String) { self.name = name; self.bundleID = bundleID; self.path = path }
}

/// An application bundle on this Mac.
public struct InstalledApp: Sendable, Equatable {
    public var path: String
    public var name: String
    public var bundleID: String
    public var version: String
    public var build: String
    public var feed: URL?
    public var fromAppStore: Bool
    /// The contents of `app-update.yml`, for Electron apps.
    public var electronConfig: String?
    /// Sparkle's `SUPublicEDKey`: the key the developer signs every download with.
    public var edKey: String?

    public init(path: String, name: String, bundleID: String, version: String, build: String, feed: URL? = nil,
                fromAppStore: Bool = false, electronConfig: String? = nil, edKey: String? = nil) {
        self.path = path; self.name = name; self.bundleID = bundleID; self.version = version; self.build = build
        self.feed = feed; self.fromAppStore = fromAppStore; self.electronConfig = electronConfig; self.edKey = edKey
    }

    public var ref: AppRef { AppRef(name: name, bundleID: bundleID, path: path) }
}

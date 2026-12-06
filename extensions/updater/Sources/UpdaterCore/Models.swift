import Foundation

public enum UpdateSource: String, Codable, Sendable, CaseIterable {
    case brewFormula, brewCask, npm, appStore, sparkle, electron, caskIndex

    public var label: String {
        switch self {
        case .brewFormula: return "Brew"
        case .brewCask: return "Cask"
        case .npm: return "npm"
        case .appStore: return "App Store"
        case .sparkle: return "App feed"
        case .electron: return "Release feed"
        case .caskIndex: return "Web"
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

    public var title: String {
        switch self {
        case .brewUpgrade, .npmInstall: return "Update"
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

    public init(name: String, installed: String, latest: String, source: UpdateSource, action: UpdateAction,
                appPath: String? = nil, notes: URL? = nil, critical: Bool = false) {
        self.name = name; self.installed = installed; self.latest = latest; self.source = source
        self.action = action; self.appPath = appPath; self.notes = notes; self.critical = critical
    }

    public var id: String { appPath ?? "\(source.rawValue):\(name)" }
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

    public init(path: String, name: String, bundleID: String, version: String, build: String, feed: URL? = nil,
                fromAppStore: Bool = false, electronConfig: String? = nil) {
        self.path = path; self.name = name; self.bundleID = bundleID; self.version = version; self.build = build
        self.feed = feed; self.fromAppStore = fromAppStore; self.electronConfig = electronConfig
    }
}

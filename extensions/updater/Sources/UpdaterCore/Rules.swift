import Foundation

/// Your choices about particular apps, saved by bundle identifier so they follow an app that is moved or renamed.
/// Every field decodes on its own, so an older or partly damaged save keeps the rest.
public struct AppRules: Codable, Equatable, Sendable {
    /// Apps whose beta releases you want to hear about.
    public var betas: Set<String> = []
    /// Apps never offered to Homebrew (bundle identifiers, or paths for apps that had none on record).
    public var neverAdopt: Set<String> = []
    /// Where to look for updates to apps Updater can't work out by itself.
    public var sources: [String: ManualSource] = [:]
    /// Offer apps that update themselves for adoption too.
    public var showSelfUpdating = false
    public init() {}

    private enum CodingKeys: String, CodingKey { case betas, neverAdopt, sources, showSelfUpdating }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        betas = (try? c.decodeIfPresent(Set<String>.self, forKey: .betas)) ?? []
        neverAdopt = (try? c.decodeIfPresent(Set<String>.self, forKey: .neverAdopt)) ?? []
        sources = (try? c.decodeIfPresent([String: ManualSource].self, forKey: .sources)) ?? [:]
        showSelfUpdating = (try? c.decodeIfPresent(Bool.self, forKey: .showSelfUpdating)) ?? false
    }

    /// Betas count for apps you opted in, and for any app already running one: someone on 1.9.5b1 needs to hear
    /// about 1.9.5b2 and 1.9.5.
    public func includesBetas(bundleID: String, installed: String, build: String = "") -> Bool {
        betas.contains(bundleID) || Version.isPrerelease(installed) || Version.isPrerelease(build)
    }
}

/// Which apps the Adopt page offers.
public enum AdoptPolicy {
    public struct Exception: Sendable {
        public let bundleIDs: [String]
        public let name: String
        public let reason: String
    }

    /// Apps never offered, whatever Homebrew's catalogue says. Adding one is one line.
    public static let exceptions: [Exception] = [
        Exception(bundleIDs: ["com.kc.ibuhs.Vehla"], name: "Vehla",
                  reason: "Vehla updates itself, and replacing it while it runs Updater isn't safe."),
        Exception(bundleIDs: ["com.microsoft.teams2", "com.microsoft.teams"], name: "Microsoft Teams",
                  reason: "Microsoft AutoUpdate keeps Teams up to date."),
        Exception(bundleIDs: ["com.microsoft.autoupdate2"], name: "Microsoft AutoUpdate",
                  reason: "It updates Microsoft's apps, itself included."),
        Exception(bundleIDs: ["com.apple.SafariTechnologyPreview"], name: "Safari Technology Preview",
                  reason: "It's updated through System Settings > Software Update."),
        Exception(bundleIDs: ["com.hegenberg.BetterTouchTool"], name: "BetterTouchTool",
                  reason: "BetterTouchTool has its own updater."),
        Exception(bundleIDs: ["com.keychron.assist"], name: "Keychron Assistant",
                  reason: "Keychron Assistant is updated by its maker, not Homebrew."),
    ]

    /// Why an app is never offered, if it isn't. An app with no identifier on record is matched by name.
    public static func exception(bundleID: String?, name: String) -> Exception? {
        if let bundleID, !bundleID.isEmpty {
            return exceptions.first { $0.bundleIDs.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame } }
        }
        return exceptions.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    public static func visible(_ items: [Adoptable], rules: AppRules) -> [Adoptable] {
        items.filter { hiddenBecause($0, rules: rules) == nil }
    }

    public enum Hidden: Equatable, Sendable { case builtIn, never, updatesItself }

    public static func hiddenBecause(_ item: Adoptable, rules: AppRules) -> Hidden? {
        if exception(bundleID: item.bundleID, name: item.name) != nil { return .builtIn }
        if rules.neverAdopt.contains(item.ruleKey) || rules.neverAdopt.contains(item.path) { return .never }
        if !rules.showSelfUpdating, item.updatesItself == true { return .updatesItself }
        return nil
    }
}

/// A place to look for an app's updates, added by hand.
public enum ManualSource: Codable, Equatable, Sendable {
    /// A Sparkle appcast.
    case appcast(URL)
    /// The newest release of a GitHub repository.
    case github(owner: String, repo: String)
    /// A Homebrew cask, for apps whose cask goes by another name.
    case cask(String)

    /// It gives versions itself, rather than pointing at a cask.
    public var isFeed: Bool { if case .cask = self { return false }; return true }

    public var kind: String {
        switch self {
        case .appcast: return "Feed"
        case .github: return "GitHub"
        case .cask: return "Cask"
        }
    }

    public var summary: String {
        switch self {
        case .appcast(let url): return (url.host ?? "") + url.path
        case .github(let owner, let repo): return "\(owner)/\(repo)"
        case .cask(let token): return token
        }
    }

    public enum ParseError: Error, Equatable, Sendable {
        case empty, notHTTPS, badAddress, badName

        public var message: String {
            switch self {
            case .empty: return "Enter a feed address, a GitHub repository or a Homebrew cask."
            case .notHTTPS: return "Only https:// addresses are allowed."
            case .badAddress: return "That isn't a web address Updater can read."
            case .badName: return "Use a feed address, owner/repo, or a cask name such as \"dockdoor\"."
            }
        }
    }

    /// Reads what you typed: a feed's address, a GitHub repository (`owner/repo` or its address), or a cask name.
    public static func parse(_ text: String) -> Result<ManualSource, ParseError> {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return .failure(.empty) }
        guard s.count <= 2048, !s.contains(where: { $0.isWhitespace }) else { return .failure(.badAddress) }
        if s.contains("://") {
            guard let url = URL(string: s), let scheme = url.scheme?.lowercased() else { return .failure(.badAddress) }
            guard scheme == "https" else { return .failure(.notHTTPS) }
            guard let host = url.host?.lowercased(), host.contains("."), url.user == nil, url.password == nil else {
                return .failure(.badAddress)
            }
            if host == "github.com" || host == "www.github.com" {
                let parts = url.path.split(separator: "/").map(String.init)
                guard parts.count >= 2, isGitHubName(parts[0]), isGitHubName(parts[1]) else { return .failure(.badAddress) }
                return .success(.github(owner: parts[0], repo: trimGit(parts[1])))
            }
            return .success(.appcast(url))
        }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2 {
            guard isGitHubName(parts[0]), isGitHubName(parts[1]) else { return .failure(.badName) }
            return .success(.github(owner: parts[0], repo: trimGit(parts[1])))
        }
        let token = s.lowercased()
        guard parts.count == 1, isCaskToken(token) else { return .failure(.badName) }
        return .success(.cask(token))
    }

    static func isGitHubName(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 100 && s != "." && !s.contains("..")
            && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    static func isCaskToken(_ s: String) -> Bool {
        guard let first = s.first, first.isASCII, first.isLetter || first.isNumber, s.count <= 100 else { return false }
        return PackageName.isSafe(s) && s.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || "-@.+".contains($0)) }
    }

    private static func trimGit(_ repo: String) -> String {
        repo.hasSuffix(".git") && repo.count > 4 ? String(repo.dropLast(4)) : repo
    }
}

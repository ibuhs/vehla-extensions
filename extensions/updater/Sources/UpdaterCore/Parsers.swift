import Foundation

public enum Parsers {
    /// `brew outdated --json=v2`
    public static func brewOutdated(_ data: Data) -> [Update] { brewOutdatedChecked(data) ?? [] }

    /// As `brewOutdated`, but nil when the output isn't Homebrew's list at all, so a failed check is never taken
    /// to mean "nothing is outdated".
    public static func brewOutdatedChecked(_ data: Data) -> [Update]? {
        struct Output: Decodable {
            struct Item: Decodable {
                let name: String
                let installed_versions: Versions
                let current_version: String
                let pinned: Bool?
            }
            let formulae: [Item]
            let casks: [Item]
        }
        guard let output = try? JSONDecoder().decode(Output.self, from: data) else { return nil }
        func map(_ items: [Output.Item], cask: Bool) -> [Update] {
            items.filter { $0.pinned != true && PackageName.isSafe($0.name) }.map {
                Update(name: $0.name, installed: Version.clean($0.installed_versions.last), latest: Version.clean($0.current_version),
                       source: cask ? .brewCask : .brewFormula, action: .brewUpgrade(name: $0.name, cask: cask))
            }
        }
        return map(output.formulae, cask: false) + map(output.casks, cask: true)
    }

    /// Homebrew gives a list for formulae and a plain string for some casks.
    struct Versions: Decodable {
        let last: String
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let list = try? c.decode([String].self) { last = list.last ?? "" } else { last = try c.decode(String.self) }
        }
    }

    /// `npm outdated -g --json`
    public static func npmOutdated(_ data: Data) -> [Update] {
        struct Item: Decodable { let current: String?; let latest: String? }
        guard let map = try? JSONDecoder().decode([String: Item].self, from: data) else { return [] }
        return map.compactMap { name, item -> Update? in
            guard PackageName.isSafe(name), let current = item.current, let latest = item.latest,
                  Version.isNewer(latest, than: current) else { return nil }
            return Update(name: name, installed: current, latest: latest, source: .npm, action: .npmInstall(name: name))
        }
        .sorted { $0.name < $1.name }
    }

    /// Apple's lookup service.
    public static func appStore(_ data: Data) -> (version: String, trackID: Int)? {
        struct Output: Decodable {
            struct Result: Decodable { let version: String?; let trackId: Int?; let kind: String? }
            let results: [Result]
        }
        guard let output = try? JSONDecoder().decode(Output.self, from: data),
              let hit = output.results.first(where: { $0.kind == "mac-software" }) ?? output.results.first,
              let version = hit.version, let id = hit.trackId else { return nil }
        return (version, id)
    }

    /// What a cask may do and still be taken over from here: copy an app, link a command, and remove its own files
    /// when uninstalled. Installer packages, scripts and system extensions need more than that, often a password.
    static let plainArtifacts: Set<String> = ["app", "target", "zap", "uninstall", "binary", "manpage",
                                              "bash_completion", "zsh_completion", "fish_completion"]

    /// A single cask from formulae.brew.sh, accepted only when one of its apps is installed under this file name.
    public static func cask(_ data: Data, token: String, appFileName: String, bundleID: String) -> Cask? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = object["version"] as? String, version != "latest",
              object["deprecated"] as? Bool != true, object["disabled"] as? Bool != true,
              let artifacts = object["artifacts"] as? [[String: Any]] else { return nil }
        let targets = appTargets(artifacts)
        let installsThisFile = targets.contains { ($0 as NSString).lastPathComponent == appFileName }
        let sameApp = names(artifacts, bundleID: bundleID)
        // A cask that installs through a package (Microsoft Office, Zoom) names no app file, but it does name the
        // app's bundle identifier. That is enough to read its version, never to adopt it.
        guard installsThisFile || sameApp else { return nil }
        let homepage = (object["homepage"] as? String).flatMap(URL.init(string:))
        let kinds = Set(artifacts.flatMap(\.keys))
        let dependsOn = object["depends_on"] as? [String: Any] ?? [:]
        let plain = installsThisFile && kinds.isSubset(of: plainArtifacts) && dependsOn["cask"] == nil && dependsOn["formula"] == nil
        return Cask(token: token, version: Version.clean(version), homepage: homepage?.scheme == "https" ? homepage : nil,
                    selfUpdates: object["auto_updates"] as? Bool == true, sameApp: sameApp,
                    targets: installsThisFile ? targets : [], plain: plain)
    }

    /// Where each app the cask installs ends up: the catalogue gives the full path, renames included.
    public static func appTargets(_ artifacts: [[String: Any]]) -> [String] {
        artifacts.compactMap { artifact -> String? in
            guard let entries = artifact["app"] as? [Any] else { return nil }
            if let target = artifact["target"] as? String, target.hasPrefix("/") { return target }
            let renamed = entries.compactMap { ($0 as? [String: Any])?["target"] as? String }.first
            guard let name = renamed ?? (entries.first as? String) else { return nil }
            return name.hasPrefix("/") ? name : "/Applications/" + (name as NSString).lastPathComponent
        }
    }

    /// Whether the bundle identifier appears among what the cask quits or removes (`~/Library/Preferences/<id>.plist`
    /// and the like), as a whole identifier rather than the start of a longer one.
    static func names(_ artifacts: [[String: Any]], bundleID: String) -> Bool {
        guard bundleID.contains("."),
              let data = try? JSONSerialization.data(withJSONObject: artifacts, options: [.withoutEscapingSlashes]) else { return false }
        let text = String(decoding: data, as: UTF8.self)
        let id = NSRegularExpression.escapedPattern(for: bundleID)
        let pattern = "(?<![A-Za-z0-9_.-])\(id)(?=$|[\"/*]|\\.(plist|savedState|binarycookies|sfl\\d?|helper|ShipIt)|(?![A-Za-z0-9_.-]))"
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The names a cask for this app is likely to go by.
    public static func caskTokens(for name: String) -> [String] {
        let base = name.lowercased()
        func token(_ s: String) -> String {
            var out = ""
            for c in s {
                if c.isASCII && (c.isLetter || c.isNumber) { out.append(c) }
                else if c == "+" { out += "-plus" }
                else if c == " " || c == "-" || c == "_" || c == "." { out.append("-") }
            }
            while out.contains("--") { out = out.replacingOccurrences(of: "--", with: "-") }
            return out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
        let first = token(base)
        // Where a command-line tool already has the name, the app's cask ends in "-app".
        var tokens = [first, first.replacingOccurrences(of: "-", with: ""), first + "-app", first + "-desktop"]
        // "Bartender 5" is the cask "bartender".
        let words = base.split(separator: " ")
        if words.count > 1, words.last!.allSatisfy(\.isNumber) { tokens.append(token(words.dropLast().joined(separator: " "))) }
        // "zoom.us" is the cask "zoom".
        if let dot = base.firstIndex(of: "."), dot != base.startIndex { tokens.append(token(String(base[..<dot]))) }
        var seen = Set<String>()
        return tokens.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// `app-update.yml` inside Electron apps: only the simple keys matter.
    public static func electronFeed(_ yaml: String) -> ElectronFeed? {
        var values: [String: String] = [:]
        for line in yaml.split(whereSeparator: \.isNewline) {
            guard !line.hasPrefix(" "), let colon = line.firstIndex(of: ":") else { continue }
            values[String(line[..<colon])] = line[line.index(after: colon)...]
                .trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
        }
        switch values["provider"] {
        case "github":
            guard let owner = values["owner"], let repo = values["repo"], PackageName.isSafe(owner), PackageName.isSafe(repo),
                  !owner.contains("/"), !repo.contains("/") else { return nil }
            return .github(owner: owner, repo: repo)
        case "generic":
            guard let raw = values["url"], let url = URL(string: raw), url.scheme == "https" else { return nil }
            return .generic(url.appendingPathComponent("latest-mac.yml"))
        default:
            return nil
        }
    }

    public static func yamlVersion(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).first { $0.hasPrefix("version:") }
            .map { $0.dropFirst("version:".count).trimmingCharacters(in: CharacterSet(charactersIn: " '\"")) }
    }

    /// The newest of a list of GitHub releases (`/releases`), betas included only when asked for. Drafts never.
    public static func githubReleases(_ data: Data, includeBetas: Bool) -> (version: String, page: URL?, beta: Bool)? {
        struct Release: Decodable { let tag_name: String; let html_url: String?; let prerelease: Bool?; let draft: Bool? }
        guard let releases = try? JSONDecoder().decode([Release].self, from: data) else { return nil }
        let usable = releases.filter { release in
            let version = Version.clean(release.tag_name)
            let beta = release.prerelease == true || Version.isPrerelease(version)
            return release.draft != true && (includeBetas || !beta) && version.first?.isNumber == true
        }
        guard let newest = usable.max(by: { Version.compare($0.tag_name, $1.tag_name) == .orderedAscending }) else { return nil }
        let version = Version.clean(newest.tag_name)
        let page = newest.html_url.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        return (version, page, newest.prerelease == true || Version.isPrerelease(version))
    }

    public static func githubRelease(_ data: Data) -> (version: String, page: URL?)? {
        struct Release: Decodable { let tag_name: String; let html_url: String?; let prerelease: Bool?; let draft: Bool? }
        guard let r = try? JSONDecoder().decode(Release.self, from: data), r.prerelease != true, r.draft != true else { return nil }
        return (Version.clean(r.tag_name), r.html_url.flatMap(URL.init(string:)))
    }
}

public enum ElectronFeed: Equatable, Sendable {
    case github(owner: String, repo: String)
    case generic(URL)
}

/// Package names end up as command arguments, so anything that isn't plainly a name is refused.
public enum PackageName {
    public static func isSafe(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && !name.contains("..")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "@/._+-".contains($0)) }
    }
}

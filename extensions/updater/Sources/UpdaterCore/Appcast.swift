import Foundation

/// The newest release in a Sparkle update feed.
public struct AppcastItem: Sendable, Equatable {
    public var build = ""
    public var short = ""
    public var minimumSystem: String?
    public var notes: URL?
    public var critical = false
    public var channel: String?
    /// The full download, when the feed gives one Updater can verify and install.
    public var download: SparkleDownload?
    /// Sparkle won't install this release automatically over a build older than this (a paid upgrade, say).
    public var minimumAutoupdate: String?
    /// For example "arm64": the release runs only on that kind of Mac.
    public var hardware: [String] = []

    public var display: String { short.isEmpty ? build : short }
    /// In a channel of its own, or numbered as a test release.
    public var isBeta: Bool { channel != nil || Version.isPrerelease(display) || Version.isPrerelease(build) }
}

public enum Appcast {
    /// The newest release this system can run. Releases in a channel (beta and the like) count only when
    /// `includeBetas` is on, as Sparkle itself does for an app that opted in.
    public static func newest(in data: Data, systemVersion: String, includeBetas: Bool = false,
                              appleSilicon: Bool = Appcast.isAppleSilicon) -> AppcastItem? {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.parse()
        return delegate.items
            .filter { (includeBetas || $0.channel == nil) && !($0.build.isEmpty && $0.short.isEmpty) }
            .filter { item in item.minimumSystem.map { Version.compare($0, systemVersion) != .orderedDescending } ?? true }
            .filter { appleSilicon || !$0.hardware.contains("arm64") }
            .max { Version.compare($0.build.isEmpty ? $0.short : $0.build, $1.build.isEmpty ? $1.short : $1.build) == .orderedAscending }
    }

    /// Sparkle compares build numbers, so do the same when the feed gives one.
    public static func isUpdate(_ item: AppcastItem, for app: InstalledApp) -> Bool {
        if !item.build.isEmpty, !app.build.isEmpty { return Version.isNewer(item.build, than: app.build) }
        return Version.isNewer(item.display, thanVersion: app.version, build: app.build)
    }

    /// What Updater may install itself for this app: a full download signed with the key the app carries, and not
    /// a release the developer wants installed by hand.
    public static func installable(_ item: AppcastItem, for app: InstalledApp) -> SparkleDownload? {
        guard let download = item.download, SparkleDownload.publicKey(app.edKey) != nil else { return nil }
        if let minimum = item.minimumAutoupdate, !app.build.isEmpty, Version.isNewer(minimum, than: app.build) { return nil }
        return download
    }

    public static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [AppcastItem] = []
        private var current: AppcastItem?
        private var text = ""
        private var deltas = 0

        /// Sparkle's elements, whether a feed writes them "sparkle:version" or as `<version xmlns="…sparkle">`.
        private func local(_ name: String) -> String { name.hasPrefix("sparkle:") ? String(name.dropFirst(8)) : name }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            text = ""
            switch local(name) {
            case "item": current = AppcastItem()
            case "deltas": deltas += 1
            case "enclosure" where deltas == 0 && attributes["sparkle:deltaFrom"] == nil:
                // A feed can list downloads for other systems too; only the Mac one counts.
                if let os = attributes["sparkle:os"], os.lowercased() != "macos" { break }
                if let v = attributes["sparkle:version"] { current?.build = v }
                if let v = attributes["sparkle:shortVersionString"] { current?.short = v }
                current?.download = SparkleDownload(enclosure: attributes)
            case "criticalUpdate": current?.critical = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Outside an item (the feed's own <channel>, say) there is nothing to fill in.
            switch local(name) {
            case "item": if let current { items.append(current) }; current = nil
            case "deltas": deltas = max(0, deltas - 1)
            case "version": if !value.isEmpty { current?.build = value }
            case "shortVersionString": if !value.isEmpty { current?.short = value }
            case "minimumSystemVersion": if !value.isEmpty { current?.minimumSystem = value }
            case "channel": if !value.isEmpty { current?.channel = value }
            case "minimumAutoupdateVersion": if !value.isEmpty { current?.minimumAutoupdate = value }
            case "hardwareRequirements":
                current?.hardware = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            case "releaseNotesLink":
                if let url = URL(string: value), url.scheme == "https" { current?.notes = url }
            default: break
            }
            text = ""
        }
    }
}

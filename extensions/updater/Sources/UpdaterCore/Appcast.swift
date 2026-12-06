import Foundation

/// The newest release in a Sparkle update feed.
public struct AppcastItem: Sendable, Equatable {
    public var build = ""
    public var short = ""
    public var minimumSystem: String?
    public var notes: URL?
    public var critical = false
    public var channel: String?

    public var display: String { short.isEmpty ? build : short }
}

public enum Appcast {
    /// The newest stable release this system can run. Beta channels are skipped.
    public static func newest(in data: Data, systemVersion: String) -> AppcastItem? {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.parse()
        return delegate.items
            .filter { $0.channel == nil && !($0.build.isEmpty && $0.short.isEmpty) }
            .filter { item in item.minimumSystem.map { Version.compare($0, systemVersion) != .orderedDescending } ?? true }
            .max { Version.compare($0.build.isEmpty ? $0.short : $0.build, $1.build.isEmpty ? $1.short : $1.build) == .orderedAscending }
    }

    /// Sparkle compares build numbers, so do the same when the feed gives one.
    public static func isUpdate(_ item: AppcastItem, for app: InstalledApp) -> Bool {
        if !item.build.isEmpty, !app.build.isEmpty { return Version.isNewer(item.build, than: app.build) }
        return Version.isNewer(item.display, thanVersion: app.version, build: app.build)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var items: [AppcastItem] = []
        private var current: AppcastItem?
        private var text = ""
        private var deltas = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            text = ""
            switch name {
            case "item": current = AppcastItem()
            case "sparkle:deltas": deltas += 1
            case "enclosure" where deltas == 0:
                if let v = attributes["sparkle:version"] { current?.build = v }
                if let v = attributes["sparkle:shortVersionString"] { current?.short = v }
            case "sparkle:criticalUpdate": current?.critical = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "item": if let current { items.append(current) }; current = nil
            case "sparkle:deltas": deltas -= 1
            case "sparkle:version": if !value.isEmpty { current?.build = value }
            case "sparkle:shortVersionString": if !value.isEmpty { current?.short = value }
            case "sparkle:minimumSystemVersion": if !value.isEmpty { current?.minimumSystem = value }
            case "sparkle:channel": if !value.isEmpty { current?.channel = value }
            case "sparkle:releaseNotesLink":
                if let url = URL(string: value), url.scheme == "https" { current?.notes = url }
            default: break
            }
            text = ""
        }
    }
}

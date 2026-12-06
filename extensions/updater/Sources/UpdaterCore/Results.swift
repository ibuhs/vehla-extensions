import Foundation

/// What the user has told Fresh to leave alone.
public struct Choices: Codable, Equatable, Sendable {
    public var ignored: Set<String> = []
    /// Update id to the one version being skipped.
    public var skipped: [String: String] = [:]
    public init() {}

    public func visible(_ updates: [Update]) -> [Update] {
        updates.filter { !ignored.contains($0.id) && skipped[$0.id] != $0.latest }
    }
}

public enum Results {
    /// One row per app. A Homebrew cask and the app it installed are the same thing; the Homebrew row wins because
    /// it can be updated in one click. Critical ones come first.
    public static func merge(_ updates: [Update], caskApps: [String: String]) -> [Update] {
        var byID: [String: Update] = [:]
        var brewPaths = Set<String>()
        var merged: [Update] = []
        for var update in updates where update.source == .brewCask {
            if let path = caskApps[update.name] { update.appPath = path; brewPaths.insert(path) }
            merged.append(update)
        }
        for update in updates where update.source != .brewCask {
            if let path = update.appPath, brewPaths.contains(path) {
                // Keep what only the app's own feed knows.
                if let i = merged.firstIndex(where: { $0.appPath == path }) {
                    merged[i].critical = merged[i].critical || update.critical
                    merged[i].notes = merged[i].notes ?? update.notes
                }
                continue
            }
            merged.append(update)
        }
        for update in merged where byID[update.id] == nil { byID[update.id] = update }
        return byID.values.sorted {
            if $0.critical != $1.critical { return $0.critical }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// What is worth interrupting for: updates not already announced at this version.
    public static func unannounced(_ updates: [Update], announced: Set<String>) -> [Update] {
        updates.filter { !announced.contains("\($0.id)@\($0.latest)") }
    }

    public static func keys(_ updates: [Update]) -> Set<String> { Set(updates.map { "\($0.id)@\($0.latest)" }) }
}

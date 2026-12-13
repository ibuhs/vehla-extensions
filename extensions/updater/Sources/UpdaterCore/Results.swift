import Foundation

/// What the user has told Updater to leave alone. Every field decodes on its own, so a save from an older version
/// (or one with a damaged field) keeps everything else.
public struct Choices: Codable, Equatable, Sendable {
    public var ignored: Set<String> = []
    /// Update id to the one version being skipped.
    public var skipped: [String: String] = [:]
    /// Update id to the moment it comes back.
    public var snoozed: [String: Date] = [:]
    public init() {}

    private enum CodingKeys: String, CodingKey { case ignored, skipped, snoozed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ignored = (try? c.decodeIfPresent(Set<String>.self, forKey: .ignored)) ?? []
        skipped = (try? c.decodeIfPresent([String: String].self, forKey: .skipped)) ?? [:]
        snoozed = (try? c.decodeIfPresent([String: Date].self, forKey: .snoozed)) ?? [:]
    }

    public enum Hidden: Equatable, Sendable { case never, skipped, snoozed }

    public func hidden(_ update: Update, now: Date = Date()) -> Hidden? {
        if ignored.contains(update.id) { return .never }
        if skipped[update.id] == update.latest { return .skipped }
        if isSnoozing(update.id, now: now) { return .snoozed }
        return nil
    }

    public func visible(_ updates: [Update], now: Date = Date()) -> [Update] {
        updates.filter { hidden($0, now: now) == nil }
    }

    /// A snooze far beyond the longest choice means the clock was moved back: it is treated as over, so nothing
    /// stays hidden for months.
    public func isSnoozing(_ id: String, now: Date = Date()) -> Bool {
        guard let until = snoozed[id] else { return false }
        return until > now && until.timeIntervalSince(now) <= Snooze.longest + 3600
    }

    public mutating func snooze(_ id: String, _ snooze: Snooze, now: Date = Date()) {
        snoozed[id] = now.addingTimeInterval(snooze.seconds)
    }

    /// Drops snoozes that have ended.
    public mutating func prune(now: Date = Date()) {
        snoozed = snoozed.filter { isSnoozing($0.key, now: now) }
    }

    /// How many are hidden of each kind, for settings.
    public func counts(now: Date = Date()) -> (never: Int, skipped: Int, snoozed: Int) {
        (ignored.count, skipped.count, snoozed.keys.filter { isSnoozing($0, now: now) }.count)
    }

    public var isEmpty: Bool { ignored.isEmpty && skipped.isEmpty && snoozed.isEmpty }
}

/// How long an update can be put off.
public enum Snooze: Int, CaseIterable, Sendable {
    case day = 1, threeDays = 3, week = 7
    public var seconds: TimeInterval { Double(rawValue) * 86_400 }
    public var title: String {
        switch self {
        case .day: return "1 day"
        case .threeDays: return "3 days"
        case .week: return "1 week"
        }
    }
    static var longest: TimeInterval { allCases.map(\.seconds).max() ?? 0 }
}

public enum Results {
    /// One row per app. A Homebrew cask and the app it installed are the same thing; the Homebrew row wins because
    /// it can be updated in one click. Critical ones come first.
    public static func merge(_ updates: [Update], caskApps: [String: String]) -> [Update] {
        var byID: [String: Update] = [:]
        var brewPaths = Set<String>()
        var merged: [Update] = []
        for var update in updates where update.source == .brewCask {
            if let path = caskApps[update.name] { update.appPath = path }
            if let path = update.appPath { brewPaths.insert(path) }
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

    /// The list after a quick look at Homebrew, npm and the apps on disk. A source that couldn't be asked (nil)
    /// keeps its rows. An app whose version changed since the list was made stays only if it is still behind;
    /// one that was removed goes.
    public static func refresh(_ previous: [Update], brew: [Update]?, npm: [Update]?, caskApps: [String: String],
                               app: (String) -> InstalledApp?) -> [Update] {
        var kept: [Update] = []
        for var update in previous {
            switch update.source {
            case .brewFormula, .brewCask: if brew == nil { kept.append(update) }
            case .npm: if npm == nil { kept.append(update) }
            case .appStore, .sparkle, .electron, .caskIndex, .github:
                guard let path = update.appPath else { kept.append(update); continue }
                guard let now = app(path) else { continue }
                if now.version != update.installed {
                    guard Version.isNewer(update.latest, thanVersion: now.version, build: now.build) else { continue }
                    update.installed = now.version
                }
                kept.append(update)
            }
        }
        return merge(kept + (brew ?? []) + (npm ?? []), caskApps: caskApps)
    }

    /// What is worth interrupting for: updates not already announced at this version.
    public static func unannounced(_ updates: [Update], announced: Set<String>) -> [Update] {
        updates.filter { !announced.contains("\($0.id)@\($0.latest)") }
    }

    public static func keys(_ updates: [Update]) -> Set<String> { Set(updates.map { "\($0.id)@\($0.latest)" }) }
}

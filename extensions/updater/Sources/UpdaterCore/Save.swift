import Foundation

public struct UpdaterSettings: Codable, Equatable, Sendable {
    public var sources = ScanOptions()
    public var everyHours = 6
    public var activities = ActivitySettings()

    public init() {}

    private enum CodingKeys: String, CodingKey { case sources, everyHours, activities }

    /// Field by field, so one unreadable value never resets the others.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sources = (try? c.decodeIfPresent(ScanOptions.self, forKey: .sources)) ?? ScanOptions()
        let hours = (try? c.decodeIfPresent(Int.self, forKey: .everyHours)) ?? 6
        everyHours = Schedule.choices.contains(hours) ? hours : 6
        activities = (try? c.decodeIfPresent(ActivitySettings.self, forKey: .activities)) ?? ActivitySettings()
    }
}

/// Everything Updater keeps between launches, in `updater.json`.
public struct UpdaterSave: Codable, Sendable {
    public var settings = UpdaterSettings()
    public var choices = Choices()
    public var rules = AppRules()
    public var report: ScanReport?
    public var announced: Set<String> = []

    public init(settings: UpdaterSettings, choices: Choices, rules: AppRules, report: ScanReport?, announced: Set<String>) {
        self.settings = settings; self.choices = choices; self.rules = rules; self.report = report; self.announced = announced
    }

    private enum CodingKeys: String, CodingKey { case settings, choices, rules, report, announced }

    /// Field by field: a report that no longer reads costs one check, never your settings or choices.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = (try? c.decodeIfPresent(UpdaterSettings.self, forKey: .settings)) ?? UpdaterSettings()
        choices = (try? c.decodeIfPresent(Choices.self, forKey: .choices)) ?? Choices()
        rules = (try? c.decodeIfPresent(AppRules.self, forKey: .rules)) ?? AppRules()
        report = try? c.decodeIfPresent(ScanReport.self, forKey: .report)
        announced = (try? c.decodeIfPresent(Set<String>.self, forKey: .announced)) ?? []
    }
}

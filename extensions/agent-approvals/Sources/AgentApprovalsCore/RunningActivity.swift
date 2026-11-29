import Foundation

/// The one-line status shown in the closed Notch while agents are working.
public struct RunningStatus: Equatable, Sendable {
    public var title: String
    public var detail: String?
    public var since: Date?

    /// nil when nothing is working.
    public static func make(_ running: [AgentSession]) -> RunningStatus? {
        guard let lead = running.first else { return nil }
        let doing = lead.activity ?? lead.task ?? "Working"
        let source = lead.source == .claude ? "" : " (\(lead.source.name))"
        let others = running.count - 1
        return RunningStatus(
            title: RiskAssessor.truncate("\(lead.project)\(source) · \(doing)", 64),
            detail: others > 0 ? "+\(others) more agent\(others == 1 ? "" : "s")" : nil,
            since: lead.turnStartedAt ?? lead.startedAt)
    }
}

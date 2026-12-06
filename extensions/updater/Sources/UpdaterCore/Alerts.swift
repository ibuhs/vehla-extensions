/// Which live activities may appear in the closed Notch. The master switch silences both kinds.
public struct ActivitySettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var newUpdates = true
    public var progress = true
    public init() {}

    public var showsNewUpdates: Bool { enabled && newUpdates }
    public var showsProgress: Bool { enabled && progress }
}

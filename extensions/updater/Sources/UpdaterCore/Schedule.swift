import Foundation

public enum Schedule {
    public static let choices = [4, 6, 8, 12, 24]

    /// Seconds until the next check. The first one waits a little so it doesn't compete with Vehla starting up.
    public static func wait(lastCheck: Date?, everyHours: Int, now: Date = Date()) -> TimeInterval {
        let interval = Double(max(1, everyHours)) * 3600
        guard let lastCheck else { return 30 }
        // A clock that moved backwards mustn't postpone checking forever.
        let elapsed = max(0, now.timeIntervalSince(lastCheck))
        return max(30, interval - elapsed)
    }
}

import Foundation

/// Runs `work` on the main thread whichever thread a system callback arrives on. The callbacks themselves are marked
/// `@Sendable` so Swift doesn't assume they're already on the main thread and stop the app if one isn't.
func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async(execute: work) }
}

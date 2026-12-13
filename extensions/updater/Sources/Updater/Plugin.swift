import AppKit
import SwiftUI
import VehlaNotchSDK

@objc(UpdaterPlugin)
public final class UpdaterPlugin: NSObject, VehlaNotchPlugin {
    public let apiVersion = VehlaNotchAPIVersion
    @MainActor private let model = UpdaterModel()

    @MainActor
    public func notchDidStart(_ host: any VehlaNotchHost) { model.start(VehlaNotch(host)) }

    @MainActor
    public func notchWillStop() { model.stop() }

    @MainActor
    public func makeTabViewController(_ tabID: String) -> NSViewController? {
        guard tabID == "updater" else { return nil }
        return NSHostingController(rootView: UpdaterTabView(model: model))
    }

    @MainActor
    public func tab(_ tabID: String, isVisible: Bool) {
        guard tabID == "updater" else { return }
        if isVisible { model.tabShown() } else { model.tabHidden() }
    }

    @MainActor
    public func activity(_ activityID: String, performAction actionID: String) {
        model.activityAction(activityID, actionID)
    }
}

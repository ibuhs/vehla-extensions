import Foundation

public enum Apps {
    public static var folders: [String] { ["/Applications", NSHomeDirectory() + "/Applications"] }

    /// Applications in the usual folders and one level of subfolders. Apple's own come with macOS, so they're left out.
    public static func installed(in folders: [String] = Apps.folders) -> [InstalledApp] {
        let fm = FileManager.default
        var paths: [String] = []
        for folder in folders {
            for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where !name.hasPrefix(".") {
                let path = folder + "/" + name
                if name.hasSuffix(".app") { paths.append(path); continue }
                for inner in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where inner.hasSuffix(".app") {
                    paths.append(path + "/" + inner)
                }
            }
        }
        return paths.compactMap(read).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func read(_ path: String) -> InstalledApp? {
        let contents = path + "/Contents"
        guard let data = FileManager.default.contents(atPath: contents + "/Info.plist"),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String else { return nil }
        let store = FileManager.default.fileExists(atPath: contents + "/_MASReceipt/receipt")
        if bundleID.hasPrefix("com.apple.") && !store { return nil }
        let version = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String) ?? ""
        guard !version.isEmpty else { return nil }
        let feed = (info["SUFeedURL"] as? String).flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        return InstalledApp(
            path: path, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension,
            bundleID: bundleID, version: version, build: (info["CFBundleVersion"] as? String) ?? "",
            feed: feed?.scheme == "https" ? feed : nil, fromAppStore: store,
            electronConfig: try? String(contentsOfFile: contents + "/Resources/app-update.yml", encoding: .utf8),
            edKey: (info["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

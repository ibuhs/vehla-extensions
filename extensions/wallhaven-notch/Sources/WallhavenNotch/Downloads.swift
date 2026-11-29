import Foundation

/// Where "Download" saves: the folder picked in the tab, or Downloads.
enum DownloadFolder {
    enum FolderError: LocalizedError, Equatable {
        case isAFile(String), cannotUse(String)
        var errorDescription: String? {
            switch self {
            case .isAFile(let path): return "\(path) is a file, not a folder."
            case .cannotUse(let path): return "Couldn't save to \(path). Check the folder and Vehla's access to it."
            }
        }
    }

    static func url(for chosen: String?, home: String = NSHomeDirectory()) -> URL {
        if let chosen, chosen.hasPrefix("/") { return URL(fileURLWithPath: chosen, isDirectory: true) }
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Downloads", isDirectory: true)
    }

    static func display(_ folder: URL, home: String = NSHomeDirectory()) -> String {
        let path = folder.path
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// `wallhaven-<id>.<extension>`, using only characters that can't change which folder it lands in.
    static func fileName(for wallpaper: Wallpaper) -> String {
        let id = wallpaper.id.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let ext = wallpaper.path.pathExtension.lowercased()
        return "wallhaven-\(id.isEmpty ? "image" : id).\(["jpg", "jpeg", "png"].contains(ext) ? ext : "jpg")"
    }

    /// Creates the folder if needed and returns where the wallpaper goes, and whether it is already there.
    static func destination(for wallpaper: Wallpaper, in folder: URL) throws -> (file: URL, exists: Bool) {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw FolderError.isAFile(display(folder)) }
        } else {
            do { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
            catch { throw FolderError.cannotUse(display(folder)) }
        }
        let file = folder.appendingPathComponent(fileName(for: wallpaper))
        return (file, fm.fileExists(atPath: file.path))
    }
}

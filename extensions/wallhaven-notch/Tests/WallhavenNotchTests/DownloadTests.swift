import Foundation
import Testing
@testable import WallhavenNotch

private func wallpaper(_ id: String, _ path: String = "https://w.wallhaven.cc/full/ab/wallhaven-abc.png") -> Wallpaper {
    let url = URL(string: path)!
    return Wallpaper(id: id, url: url, path: url, resolution: "1920x1080", fileSize: nil, colors: [],
                     thumbs: .init(large: url, original: url, small: url), views: nil, favorites: nil)
}

@Suite struct DownloadFolderTests {
    @Test func usesTheChosenFolderOrDownloads() {
        for chosen in [nil, "", "not/absolute"] {
            #expect(DownloadFolder.url(for: chosen, home: "/Users/me").path == "/Users/me/Downloads")
        }
        #expect(DownloadFolder.url(for: "/Volumes/Drive/My Walls", home: "/Users/me").path == "/Volumes/Drive/My Walls")
    }

    @Test func shortensTheHomeFolderForDisplay() {
        #expect(DownloadFolder.display(URL(fileURLWithPath: "/Users/me/Pictures"), home: "/Users/me") == "~/Pictures")
        #expect(DownloadFolder.display(URL(fileURLWithPath: "/Users/meg/x"), home: "/Users/me") == "/Users/meg/x")
    }

    @Test func fileNamesCannotLeaveTheFolder() {
        #expect(DownloadFolder.fileName(for: wallpaper("abc123")) == "wallhaven-abc123.png")
        #expect(DownloadFolder.fileName(for: wallpaper("../../etc/x")) == "wallhaven-etcx.png")
        #expect(DownloadFolder.fileName(for: wallpaper("", "https://w.wallhaven.cc/a.sh")) == "wallhaven-image.jpg")
    }

    @Test func createsTheFolderAndNoticesExistingDownloads() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("a/b", isDirectory: true)
        let first = try DownloadFolder.destination(for: wallpaper("abc"), in: folder)
        #expect(!first.exists && FileManager.default.fileExists(atPath: folder.path))
        try Data("x".utf8).write(to: first.file)
        #expect(try DownloadFolder.destination(for: wallpaper("abc"), in: folder).exists)
        #expect(throws: DownloadFolder.FolderError.self) {
            try DownloadFolder.destination(for: wallpaper("abc"), in: first.file)
        }
    }
}

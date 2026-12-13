import Foundation
import Testing
@testable import UpdaterCore

@Suite struct VersionTests {
    @Test(arguments: [("1.2.1", "1.2"), ("1.10", "1.9"), ("v2.0", "1.9.9"), ("2024.10", "2024.9"),
                      ("2.0.0", "2.0.0-beta.3"), ("2.0.0-beta.10", "2.0.0-beta.2"), ("3.1,500", "3.0,900")])
    func newer(latest: String, installed: String) {
        #expect(Version.isNewer(latest, than: installed))
        #expect(!Version.isNewer(installed, than: latest))
    }

    @Test(arguments: [("1.2", "1.2.0"), ("v1.2", "1.2"), ("1.2.3 (456)", "1.2.3"), ("latest", "1.0"), ("", "1.0"), ("1.0", "")])
    func notNewer(latest: String, installed: String) { #expect(!Version.isNewer(latest, than: installed)) }

    @Test func buildNumbersDoNotLookLikeUpdates() {
        #expect(!Version.isNewer("380", thanVersion: "1.4.2", build: "380"))
        #expect(!Version.isNewer("1.4.2.380", thanVersion: "1.4.2", build: "380"))
        #expect(Version.isNewer("1.5", thanVersion: "1.4.2", build: "380"))
    }
}

@Suite struct AppcastTests {
    private let feed = Data(#"""
    <?xml version="1.0"?><rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
    <item><sparkle:version>200</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString>
      <sparkle:releaseNotesLink>https://example.com/2.0.html</sparkle:releaseNotesLink><sparkle:criticalUpdate/></item>
    <item><enclosure url="x" sparkle:version="210" sparkle:shortVersionString="2.1"/>
      <sparkle:deltas><enclosure url="d" sparkle:version="999"/></sparkle:deltas></item>
    <item><sparkle:version>300</sparkle:version><sparkle:channel>beta</sparkle:channel></item>
    <item><sparkle:version>400</sparkle:version><sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion></item>
    </channel></rss>
    """#.utf8)

    @Test func picksTheNewestStableReleaseThisMacCanRun() throws {
        let item = try #require(Appcast.newest(in: feed, systemVersion: "27.2"))
        #expect(item.build == "210" && item.display == "2.1" && !item.critical)
        #expect(Appcast.newest(in: Data("<html>".utf8), systemVersion: "27") == nil)
    }

    @Test func comparesBuildNumbersLikeSparkle() throws {
        let item = try #require(Appcast.newest(in: feed, systemVersion: "27.2"))
        func app(_ version: String, _ build: String) -> InstalledApp {
            InstalledApp(path: "/a.app", name: "a", bundleID: "x", version: version, build: build)
        }
        #expect(Appcast.isUpdate(item, for: app("2.0", "200")))
        #expect(!Appcast.isUpdate(item, for: app("2.1", "210")))
        #expect(Appcast.isUpdate(item, for: app("2.0", "")))
    }
}

@Suite struct ParserTests {
    @Test func homebrew() {
        let json = Data(#"{"formulae":[{"name":"wget","installed_versions":["1.21","1.24"],"current_version":"1.25","pinned":false},{"name":"node","installed_versions":["20"],"current_version":"22","pinned":true},{"name":"-evil","installed_versions":["1"],"current_version":"2"}],"casks":[{"name":"iterm2","installed_versions":"3.5.0","current_version":"3.5.2"}]}"#.utf8)
        let found = Parsers.brewOutdated(json)
        #expect(found.map(\.name) == ["wget", "iterm2"])
        #expect(found[0].installed == "1.24" && found[0].action == .brewUpgrade(name: "wget", cask: false))
        #expect(found[1].source == .brewCask && found[1].latest == "3.5.2")
        #expect(Parsers.brewOutdated(Data("oops".utf8)).isEmpty)
    }

    @Test func npm() {
        let json = Data(#"{"typescript":{"current":"5.4.0","latest":"5.6.0"},"@scope/tool":{"current":"1.0.0","latest":"1.0.0"},"linked":{"latest":"2.0.0"}}"#.utf8)
        #expect(Parsers.npmOutdated(json).map(\.name) == ["typescript"])
        #expect(Parsers.npmOutdated(Data()).isEmpty)
    }

    @Test func appStoreLookup() throws {
        let hit = try #require(Parsers.appStore(Data(#"{"resultCount":1,"results":[{"version":"4.2","trackId":123,"kind":"mac-software"}]}"#.utf8)))
        #expect(hit.version == "4.2" && hit.trackID == 123)
        #expect(Parsers.appStore(Data(#"{"results":[]}"#.utf8)) == nil)
    }

    private func cask(_ json: String, file: String = "A.app", id: String = "com.x.a") -> Cask? {
        Parsers.cask(Data(json.utf8), token: "a", appFileName: file, bundleID: id)
    }

    @Test func caskMustInstallThisExactApp() throws {
        let json = #"{"version":"8.1,99","homepage":"https://x.example","artifacts":[{"uninstall":[{}]},{"app":["Sub/My App.app"]}]}"#
        #expect(try #require(cask(json, file: "My App.app")).version == "8.1")
        #expect(cask(json, file: "Other.app") == nil)
        #expect(cask(#"{"version":"latest","artifacts":[{"app":["A.app"]}]}"#) == nil)
        #expect(Parsers.caskTokens(for: "Visual Studio Code") == ["visual-studio-code", "visualstudiocode", "visual-studio-code-app", "visual-studio-code-desktop"])
        #expect(Parsers.caskTokens(for: "Bartender 5").contains("bartender"))
        #expect(Parsers.caskTokens(for: "zoom.us").contains("zoom"))
        #expect(!Parsers.caskTokens(for: ".hidden").contains(""))
    }

    /// Zoom and Microsoft Office install through a package: no app file, but the bundle identifier is named.
    @Test func aPackageCaskGivesAVersionButIsNeverAdopted() throws {
        let json = #"{"version":"7.2.5.90525","auto_updates":true,"artifacts":[{"uninstall":[{"pkgutil":"us.zoom.pkg.videomeeting","quit":"us.zoom.xos"}]},{"pkg":["zoomusInstallerFull.pkg"]},{"zap":[{"trash":["~/Library/Preferences/us.zoom.xos.plist"]}]}]}"#
        let found = try #require(cask(json, file: "zoom.us.app", id: "us.zoom.xos"))
        #expect(found.version == "7.2.5.90525" && found.sameApp && found.selfUpdates && !found.plain && found.targets.isEmpty)
        #expect(cask(json, file: "zoom.us.app", id: "us.zoom.other") == nil)
        let zoom = InstalledApp(path: "/Applications/zoom.us.app", name: "zoom.us", bundleID: "us.zoom.xos",
                                version: "7.2.5 (90525)", build: "7.2.5.90525")
        #expect(Adoptable.offer(found, for: zoom) == nil)
        #expect(!Version.isNewer(found.version, thanVersion: zoom.version, build: zoom.build))
        #expect(Version.isNewer("7.3.0.91000", thanVersion: zoom.version, build: zoom.build))
    }

    @Test func recognisesTheSameAppByItsIdentifier() throws {
        func same(_ artifacts: String, _ id: String = "org.local.send") throws -> Bool {
            try #require(cask(#"{"version":"1","artifacts":[{"app":["A.app"]},\#(artifacts)]}"#, id: id)).sameApp
        }
        #expect(try same(#"{"zap":[{"trash":["~/Library/Preferences/org.local.send.plist"]}]}"#))
        #expect(try same(#"{"zap":[{"trash":["~/Library/Caches/org.local.send"]}]}"#))
        #expect(try same(#"{"uninstall":[{"quit":"org.local.send"}]}"#))
        #expect(try !same(#"{"zap":[{"trash":["~/Library/Caches/org.local.sender"]}]}"#))
        #expect(try !same(#"{"zap":[{"trash":["~/Library/Caches/org.local.send.pro"]}]}"#))
        #expect(try !same(#"{"zap":[{"trash":["~/Library/Caches/other"]}]}"#))
        #expect(try !same(#"{"uninstall":[{"quit":"a"}]}"#, "a"))
    }

    @Test func appsThatUpdateThemselvesAreOpenedNotDownloaded() throws {
        func parse(_ extra: String) throws -> Bool {
            try #require(cask(#"{"version":"2","artifacts":[{"app":["A.app"]}]\#(extra)}"#)).selfUpdates
        }
        #expect(try parse(#","auto_updates":true"#))
        #expect(try !parse(#","auto_updates":null"#) && !parse(""))
        let page = URL(string: "https://a.example")!
        #expect(Scanner.caskAction(selfUpdates: true, homepage: page, path: "/A.app") == .openApp(path: "/A.app"))
        #expect(Scanner.caskAction(selfUpdates: false, homepage: page, path: "/A.app") == .openURL(page))
        #expect(Scanner.caskAction(selfUpdates: false, homepage: nil, path: "/A.app") == nil)
    }

    @Test func offersTheRightKindOfTakeOver() {
        func offer(_ latest: String, installed: String, selfUpdates: Bool = false, same: Bool = true, store: Bool = false) -> Adoptable.Method? {
            Adoptable.offer(
                Cask(token: "a", version: latest, homepage: nil, selfUpdates: selfUpdates, sameApp: same, targets: ["/Applications/A.app"]),
                for: InstalledApp(path: "/Applications/A.app", name: "A", bundleID: "com.x.a", version: installed, build: "7",
                                  fromAppStore: store))?.method
        }
        #expect(offer("2.0", installed: "2.0") == .adopt)
        #expect(offer("2.0.7", installed: "2.0") == .adopt)                 // Homebrew counts the build too
        #expect(offer("2.1", installed: "2.0") == .replace)                 // adopt would refuse a different version
        #expect(offer("2.1", installed: "2.0", selfUpdates: true) == .adopt)
        #expect(offer("1.9", installed: "2.0") == nil)                      // never go backwards
        #expect(offer("2.1", installed: "2.0", same: false) == nil)              // never replace on a name alone
        #expect(offer("2.0", installed: "2.0", selfUpdates: true, same: false) == nil)
        #expect(offer("2.0", installed: "2.0", same: false) == .adopt)           // same version, nothing replaced
        #expect(offer("2.1", installed: "2.2-beta.1", selfUpdates: true) == nil)  // a newer beta stays yours
        #expect(offer("2025.3", installed: "5.1") == nil)                         // different numbering: don't replace
        #expect(offer("2.0", installed: "2.0", store: true) == nil)
    }

    @Test func theCommandsAreExactlyThese() {
        #expect(BrewCommand.arguments(.brewAdopt(token: "x")) == ["install", "--cask", "--adopt", "x"])
        #expect(BrewCommand.arguments(.brewReplace(token: "x")) == ["install", "--cask", "--force", "x"])
        #expect(BrewCommand.arguments(.brewUpgrade(name: "w", cask: false)) == ["upgrade", "--formula", "w"])
        #expect(BrewCommand.arguments(.openApp(path: "/a")) == nil)
    }

    @Test func electron() throws {
        #expect(Parsers.electronFeed("provider: github\nowner: acme\nrepo: tool\n") == .github(owner: "acme", repo: "tool"))
        #expect(Parsers.electronFeed("provider: generic\nurl: 'https://d.example/mac'") == .generic(URL(string: "https://d.example/mac/latest-mac.yml")!))
        #expect(Parsers.electronFeed("provider: generic\nurl: http://insecure.example") == nil)
        #expect(Parsers.electronFeed("provider: github\nowner: a/../b\nrepo: x") == nil)
        #expect(Parsers.yamlVersion("version: 3.2.1\nfiles:\n  - url: a") == "3.2.1")
        #expect(Parsers.githubRelease(Data(#"{"tag_name":"v9.1","prerelease":false}"#.utf8))?.version == "9.1")
        #expect(Parsers.githubRelease(Data(#"{"tag_name":"v9.2","prerelease":true}"#.utf8)) == nil)
    }

    @Test(arguments: ["-rf", "a;rm", "a b", "$(x)", "../x", ""])
    func refusesNamesThatAreNotNames(name: String) { #expect(!PackageName.isSafe(name)) }
}

@Suite struct ResultsTests {
    private func update(_ name: String, _ source: UpdateSource, path: String? = nil, critical: Bool = false, latest: String = "2") -> Update {
        Update(name: name, installed: "1", latest: latest, source: source, action: .openApp(path: path ?? "/x"),
               appPath: path, critical: critical)
    }

    @Test func oneRowPerAppAndCriticalFirst() {
        let found = Results.merge(
            [update("iterm2", .brewCask), update("iTerm", .sparkle, path: "/Applications/iTerm.app", critical: true),
             update("alpha", .npm), update("zed", .sparkle, path: "/Applications/Zed.app")],
            caskApps: ["iterm2": "/Applications/iTerm.app"])
        #expect(found.map(\.name) == ["iterm2", "alpha", "zed"])
        #expect(found[0].critical)
    }

    @Test func ignoreAndSkip() {
        var choices = Choices()
        let a = update("a", .npm), b = update("b", .npm)
        choices.ignored.insert(a.id)
        choices.skipped[b.id] = "2"
        #expect(choices.visible([a, b]).isEmpty)
        #expect(choices.visible([update("b", .npm, latest: "3")]).count == 1)   // a newer one comes back
    }

    @Test func onlyNewThingsAreAnnounced() {
        let a = update("a", .npm)
        let seen = Results.keys([a])
        #expect(Results.unannounced([a], announced: seen).isEmpty)
        #expect(Results.unannounced([update("a", .npm, latest: "3")], announced: seen).count == 1)
    }
}

@Suite struct SystemTests {
    @Test func runsACommandAndKeepsOutputAndErrorsApart() async {
        let r = await Shell.run("/bin/sh", ["-c", "echo out; echo problem 1>&2; exit 3"])
        #expect(r.status == 3 && String(decoding: r.output, as: UTF8.self) == "out\n" && r.errors == "problem")
        #expect(await Shell.run("/no/such/tool", []).status == 127)
        // Much more than a pipe holds, on both streams, doesn't deadlock.
        let big = await Shell.run("/bin/sh", ["-c", "head -c 1000000 /dev/zero; head -c 1000000 /dev/zero 1>&2"])
        #expect(big.status == 0 && big.output.count == 1_000_000)
        #expect(await Shell.run("/bin/sleep", ["5"], timeout: 0.3).status != 0)
    }

    @Test func readsAppsAndSkipsApplesOwn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func app(_ path: String, _ info: [String: Any]) throws {
            let dir = root.appendingPathComponent(path + "/Contents")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: dir.appendingPathComponent("Info.plist"))
        }
        try app("Zed.app", ["CFBundleIdentifier": "dev.zed", "CFBundleShortVersionString": "1.0", "SUFeedURL": "https://z.example/f.xml"])
        try app("Tools/Aye.app", ["CFBundleIdentifier": "x.aye", "CFBundleVersion": "7", "SUFeedURL": "http://insecure.example"])
        try app("Safari.app", ["CFBundleIdentifier": "com.apple.Safari", "CFBundleShortVersionString": "1"])
        let found = Apps.installed(in: [root.path])
        #expect(found.map(\.name) == ["Aye", "Zed"])
        #expect(found[0].version == "7" && found[0].feed == nil && found[1].feed != nil)
    }
}

@Suite struct ScheduleTests {
    @Test func checksAFewTimesADay() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(Schedule.wait(lastCheck: nil, everyHours: 6, now: now) == 30)
        #expect(Schedule.wait(lastCheck: now, everyHours: 6, now: now) == 21_600)
        #expect(Schedule.wait(lastCheck: now.addingTimeInterval(-3600), everyHours: 6, now: now) == 18_000)
        #expect(Schedule.wait(lastCheck: now.addingTimeInterval(-90_000), everyHours: 6, now: now) == 30)
        #expect(Schedule.wait(lastCheck: now.addingTimeInterval(9999), everyHours: 6, now: now) == 21_600)
    }
}

@Suite struct ActivityTests {
    @Test func theMasterSwitchSilencesEverything() {
        var a = ActivitySettings()
        #expect(a.showsNewUpdates && a.showsProgress)
        a.progress = false
        #expect(a.showsNewUpdates && !a.showsProgress)
        a.progress = true; a.enabled = false
        #expect(!a.showsNewUpdates && !a.showsProgress)
    }
}

@Suite struct TakeOverSafetyTests {
    private func cask(targets: [String], plain: Bool = true) -> Cask {
        Cask(token: "a", version: "2", homepage: nil, selfUpdates: true, sameApp: true, targets: targets, plain: plain)
    }
    private func app(_ path: String) -> InstalledApp {
        InstalledApp(path: path, name: "A", bundleID: "com.x.a", version: "1", build: "1")
    }

    @Test func onlyWhereHomebrewWouldPutIt() {
        #expect(Adoptable.offer(cask(targets: ["/Applications/A.app"]), for: app("/Applications/A.app")) != nil)
        // Anywhere else Homebrew would install a second copy instead of adopting this one.
        #expect(Adoptable.offer(cask(targets: ["/Applications/A.app"]), for: app("/Users/me/Applications/A.app")) == nil)
        #expect(Adoptable.offer(cask(targets: ["/Applications/A.app"]), for: app("/Applications/Tools/A.app")) == nil)
        #expect(Adoptable.offer(cask(targets: ["/Applications/A Pro.app"]), for: app("/Applications/A.app")) == nil)
    }

    @Test func neverCasksThatRunInstallers() throws {
        #expect(Adoptable.offer(cask(targets: ["/Applications/A.app"], plain: false), for: app("/Applications/A.app")) == nil)
        func plain(_ extra: String) throws -> Bool {
            try #require(Parsers.cask(Data(#"{"version":"2","artifacts":[{"app":["A.app"],"target":"/Applications/A.app"}\#(extra)}"#.utf8),
                                      token: "a", appFileName: "A.app", bundleID: "com.x.a")).plain
        }
        #expect(try plain(#",{"zap":[{}]}]"#))
        #expect(try plain(#",{"binary":["a"]}]"#))
        #expect(try !plain(#",{"pkg":["A.pkg"]}]"#))
        #expect(try !plain(#",{"postflight_steps":[]}]"#))
        #expect(try !plain(#"],"depends_on":{"cask":["other"]}"#))
        #expect(try plain(#"],"depends_on":{"macos":{">=":["13"]}}"#))
    }

    @Test func readsWhereEachAppGoes() {
        #expect(Parsers.appTargets([["app": ["A.app"], "target": "/Applications/A.app"]]) == ["/Applications/A.app"])
        #expect(Parsers.appTargets([["app": ["Thorium.app", ["target": "Thorium Browser.app"]]]]) == ["/Applications/Thorium Browser.app"])
        #expect(Parsers.appTargets([["app": ["Sub/B.app"]]]) == ["/Applications/B.app"])
        #expect(Parsers.appTargets([["zap": [[:]]]]).isEmpty)
    }
}

@Suite struct ShellSafetyTests {
    @Test func aHelperLeftRunningDoesNotHangUs() async {
        let start = Date()
        // The tool exits at once but leaves a child holding its output open for 30 seconds.
        let r = await Shell.run("/bin/sh", ["-c", "sleep 30 & echo done"], timeout: 20)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(r.status == 0 && String(decoding: r.output, as: UTF8.self) == "done\n" && !r.timedOut)
    }

    @Test func aToolThatIgnoresStopIsKilled() async {
        let start = Date()
        let r = await Shell.run("/bin/sh", ["-c", "trap '' TERM; sleep 60"], timeout: 0.5)
        #expect(r.timedOut && Date().timeIntervalSince(start) < 20)
    }

    @Test func passwordHelpersAreNeverPassedOn() async {
        setenv("SUDO_ASKPASS", "/tmp/evil", 1)
        defer { unsetenv("SUDO_ASKPASS") }
        let r = await Shell.run("/bin/sh", ["-c", "echo \"[${SUDO_ASKPASS-unset}]\""])
        #expect(String(decoding: r.output, as: UTF8.self) == "[unset]\n")
    }
}

/// Remembers what a fake tool was asked to do.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    func add(_ call: [String]) { lock.lock(); calls.append(call); lock.unlock() }
    var all: [[String]] { lock.lock(); defer { lock.unlock() }; return calls }
}

/// A scratch folder with a pretend app in it.
private final class Sandbox: @unchecked Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("runner-\(UUID().uuidString)")
    var app: String { root.appendingPathComponent("Apps/A.app").path }
    var backups: URL { root.appendingPathComponent("Backups") }
    init() throws {
        let contents = URL(fileURLWithPath: app).appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try Data("<plist>old</plist>".utf8).write(to: contents.appendingPathComponent("Info.plist"))
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    var plist: String? { try? String(contentsOfFile: app + "/Contents/Info.plist", encoding: .utf8) }
}

@Suite struct RunnerTests {
    private func replace(_ path: String) -> Update {
        Update(name: "A", installed: "1", latest: "2", source: .caskIndex, action: .brewReplace(token: "a"), appPath: path)
    }
    private func runner(_ box: Sandbox, running: Bool = false, brew: String? = "/brew",
                        _ fake: @escaping Runner.Run) -> Runner {
        Runner(brew: brew, npm: "/npm", backups: box.backups, isRunning: { _ in running }, run: fake)
    }
    private func message(_ r: JobResult) -> String? { if case .failed(let f) = r { return f.message }; return nil }

    @Test func aReplaceThatFailsHalfWayPutsTheAppBack() async throws {
        let box = try Sandbox()
        let r = await runner(box) { _, _, _, _ in
            // Homebrew removed the old app, then the download failed.
            try? FileManager.default.removeItem(atPath: box.app)
            return CommandResult(status: 1, output: Data(), errors: "curl: (6) Could not resolve host: example.com")
        }.perform(replace(box.app))
        #expect(message(r)?.contains("previous copy was put back") == true)
        #expect(message(r)?.contains("download failed") == true)
        #expect(box.plist == "<plist>old</plist>")
    }

    @Test func aReplaceThatLeavesABrokenAppIsUndone() async throws {
        let box = try Sandbox()
        let r = await runner(box) { _, _, _, _ in
            try? FileManager.default.removeItem(atPath: box.app + "/Contents/Info.plist")   // half moved
            return CommandResult(status: 0, output: Data(), errors: "")
        }.perform(replace(box.app))
        #expect(message(r)?.contains("incomplete") == true && box.plist == "<plist>old</plist>")
    }

    @Test func aGoodReplaceKeepsTheOldCopyAside() async throws {
        let box = try Sandbox()
        let ran = Recorder()
        let r = await runner(box) { tool, arguments, _, _ in
            ran.add([tool] + arguments)
            try? Data("<plist>new</plist>".utf8).write(to: URL(fileURLWithPath: box.app + "/Contents/Info.plist"))
            return CommandResult(status: 0, output: Data(), errors: "")
        }.perform(replace(box.app))
        #expect(r == .done("A updated; the old copy is kept for 7 days"))
        #expect(ran.all == [["/brew", "install", "--cask", "--force", "a"]])
        #expect(box.plist == "<plist>new</plist>")
        let saved = try FileManager.default.contentsOfDirectory(atPath: box.backups.path)
        #expect(saved.count == 1)
        #expect(try String(contentsOfFile: box.backups.path + "/\(saved[0])/A.app/Contents/Info.plist", encoding: .utf8) == "<plist>old</plist>")
    }

    @Test func nothingIsTouchedWhileTheAppIsOpenOrMissing() async throws {
        let box = try Sandbox()
        let calls = Recorder()
        let open = await runner(box, running: true) { t, a, _, _ in calls.add([t] + a); return CommandResult(status: 0, output: Data(), errors: "") }
            .perform(replace(box.app))
        #expect(message(open)?.hasPrefix("Quit A first") == true)
        let gone = await runner(box) { t, a, _, _ in calls.add([t] + a); return CommandResult(status: 0, output: Data(), errors: "") }
            .perform(replace(box.root.path + "/Nope.app"))
        #expect(message(gone)?.contains("isn't where it was") == true && calls.all.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: box.backups.path))
    }

    @Test func missingToolsAndBadNamesAreExplained() async throws {
        let box = try Sandbox()
        let noBrew = await runner(box, brew: nil) { _, _, _, _ in CommandResult(status: 0, output: Data(), errors: "") }
            .perform(Update(name: "w", installed: "1", latest: "2", source: .brewFormula, action: .brewUpgrade(name: "w", cask: false)))
        #expect(message(noBrew) == "Homebrew wasn't found.")
        let bad = await runner(box) { _, _, _, _ in CommandResult(status: 0, output: Data(), errors: "") }
            .perform(Update(name: "x", installed: "1", latest: "2", source: .npm, action: .npmInstall(name: "--evil")))
        #expect(message(bad) == "That package name isn't valid.")
    }

    @Test(arguments: [
        ("sudo: a terminal is required to read the password", "administrator password"),
        ("Error: It seems the existing App is different from the one being installed.", "can't be adopted"),
        ("rm: /Applications/A.app: Operation not permitted", "App Management"),
        ("npm error code EACCES", "wasn't allowed"),
        ("==> Downloading\nError: Cask 'a' is unavailable: No Cask with this name exists.", "Cask 'a' is unavailable"),
    ])
    func explainsFailuresInWords(errors: String, expected: String) {
        #expect(Runner.explain(CommandResult(status: 1, output: Data(), errors: errors)).contains(expected))
    }

    @Test func timeoutsAndSilenceAreExplained() {
        #expect(Runner.explain(CommandResult(status: 15, output: Data(), errors: "", timedOut: true)).contains("too long"))
        #expect(Runner.explain(CommandResult(status: 3, output: Data(), errors: "")).contains("exit 3"))
    }

    @Test func oldBackupsAreRemoved() throws {
        let box = try Sandbox()
        let r = Runner(brew: nil, npm: nil, backups: box.backups, isRunning: { _ in false })
        let now = Date()
        for days in [1.0, 8.0] {
            try FileManager.default.createDirectory(at: box.backups.appendingPathComponent(Runner.stamp(now.addingTimeInterval(-days * 86_400))),
                                                    withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: box.backups.appendingPathComponent("not-a-date"), withIntermediateDirectories: true)
        r.pruneBackups(now: now)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.backups.path).count == 2)
    }
}

// MARK: - 1.4.0: betas, snooze, keeping apps out of Adopt, hand-added sources, quick refresh

@Suite struct BetaVersionTests {
    @Test(arguments: [("1.9.5b2", "1.9.4"), ("1.9.5", "1.9.5b2"), ("1.9.5b2", "1.9.5b1"), ("1.9.5rc1", "1.9.5b2"),
                      ("1.9.5", "1.9.5rc1"), ("2.0.0-beta", "2.0.0-alpha"), ("2.0.0-rc.1", "2.0.0-beta.9"),
                      ("1.9.5b10", "1.9.5b9"), ("1.9.5beta3", "1.9.5b2"), ("2.0", "2.0-preview2")])
    func ordered(newer: String, older: String) {
        #expect(Version.compare(newer, older) == .orderedDescending)
        #expect(Version.compare(older, newer) == .orderedAscending)
        #expect(Version.isNewer(newer, than: older))
    }

    @Test(arguments: ["1.9.5b1", "2.0.0-beta.2", "3.1rc1", "4.0-alpha", "5.0.0-RC.1", "1.2a1", "6.0b"])
    func preReleases(version: String) { #expect(Version.isPrerelease(version)) }

    @Test(arguments: ["1.9.5", "1.2.3-1", "2024.10", "v3.0", "1.2.3 (456)", "", "latest"])
    func releases(version: String) { #expect(!Version.isPrerelease(version)) }

    @Test func sameVersionSameTagIsSame() {
        #expect(Version.compare("1.9.5b2", "1.9.5b2") == .orderedSame)
        #expect(Version.compare("1.9.5", "1.9.5.0") == .orderedSame)
    }
}

@Suite struct BetaFeedTests {
    /// The shape of DockDoor Pro's feed: a beta in a channel above the newest stable release.
    private let feed = Data(#"""
    <?xml version="1.0"?><rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
    <item><sparkle:channel>beta</sparkle:channel><sparkle:version>1.9.5b2</sparkle:version>
      <sparkle:shortVersionString>1.9.5b2</sparkle:shortVersionString></item>
    <item><sparkle:version>1.9.4</sparkle:version><sparkle:shortVersionString>1.9.4</sparkle:shortVersionString></item>
    </channel></rss>
    """#.utf8)

    private func app(_ version: String) -> InstalledApp {
        InstalledApp(path: "/Applications/DockDoor Pro.app", name: "DockDoor Pro", bundleID: "com.x.dockdoor", version: version, build: version)
    }

    @Test func betasOnlyWhenAskedFor() throws {
        let stable = try #require(Appcast.newest(in: feed, systemVersion: "27.2"))
        #expect(stable.display == "1.9.4" && !stable.isBeta)
        #expect(!Appcast.isUpdate(stable, for: app("1.9.4")))
        let beta = try #require(Appcast.newest(in: feed, systemVersion: "27.2", includeBetas: true))
        #expect(beta.display == "1.9.5b2" && beta.isBeta)
        #expect(Appcast.isUpdate(beta, for: app("1.9.4")))
        #expect(Appcast.isUpdate(beta, for: app("1.9.5b1")))
        #expect(!Appcast.isUpdate(beta, for: app("1.9.5")))
    }

    @Test func someoneOnABetaHearsAboutBetas() {
        var rules = AppRules()
        #expect(!rules.includesBetas(bundleID: "com.x.dockdoor", installed: "1.9.4"))
        #expect(rules.includesBetas(bundleID: "com.x.dockdoor", installed: "1.9.5b1"))
        #expect(rules.includesBetas(bundleID: "com.x.other", installed: "2.0", build: "2.0b3"))
        rules.betas.insert("com.x.dockdoor")
        #expect(rules.includesBetas(bundleID: "com.x.dockdoor", installed: "1.9.4"))
    }

    @Test func aBetaRowIsMarked() {
        let plain = Update(name: "a", installed: "1", latest: "2", source: .sparkle, action: .openApp(path: "/a.app"))
        #expect(!plain.isBeta)
        #expect(Update(name: "a", installed: "1", latest: "2b1", source: .sparkle, action: .openApp(path: "/a.app")).isBeta)
        #expect(Update(name: "a", installed: "1", latest: "2", source: .sparkle, action: .openApp(path: "/a.app"), beta: true).isBeta)
    }

    @Test func githubReleaseLists() throws {
        let json = Data(#"""
        [{"tag_name":"v2.1.0-beta.1","html_url":"https://github.com/o/r/releases/2.1b","prerelease":true},
         {"tag_name":"v3.0.0","html_url":"https://github.com/o/r/releases/3","draft":true},
         {"tag_name":"v2.0.1","html_url":"https://github.com/o/r/releases/2.0.1","prerelease":false},
         {"tag_name":"nightly","prerelease":true}]
        """#.utf8)
        let stable = try #require(Parsers.githubReleases(json, includeBetas: false))
        #expect(stable.version == "2.0.1" && !stable.beta && stable.page?.absoluteString.hasSuffix("2.0.1") == true)
        let beta = try #require(Parsers.githubReleases(json, includeBetas: true))
        #expect(beta.version == "2.1.0-beta.1" && beta.beta)
        #expect(Parsers.githubReleases(Data("{}".utf8), includeBetas: true) == nil)
        #expect(Parsers.githubReleases(Data("[]".utf8), includeBetas: true) == nil)
    }
}

@Suite struct SnoozeTests {
    private let update = Update(name: "Zed", installed: "1", latest: "2", source: .sparkle, action: .openApp(path: "/Z.app"),
                                appPath: "/Applications/Zed.app")
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func hiddenUntilTheSnoozeEnds() {
        var choices = Choices()
        choices.snooze(update.id, .threeDays, now: now)
        #expect(choices.hidden(update, now: now) == .snoozed)
        #expect(choices.visible([update], now: now.addingTimeInterval(2.9 * 86_400)).isEmpty)
        #expect(choices.visible([update], now: now.addingTimeInterval(3.01 * 86_400)) == [update])
    }

    @Test(arguments: Snooze.allCases)
    func everyLength(length: Snooze) {
        var choices = Choices()
        choices.snooze(update.id, length, now: now)
        #expect(choices.isSnoozing(update.id, now: now.addingTimeInterval(length.seconds - 60)))
        #expect(!choices.isSnoozing(update.id, now: now.addingTimeInterval(length.seconds + 60)))
    }

    @Test func aClockMovedBackDoesNotHideForMonths() {
        var choices = Choices()
        choices.snooze(update.id, .week, now: now)
        #expect(!choices.isSnoozing(update.id, now: now.addingTimeInterval(-90 * 86_400)))
    }

    @Test func endedSnoozesAreForgottenAndCounted() {
        var choices = Choices()
        choices.snooze("a", .day, now: now)
        choices.snooze("b", .week, now: now)
        choices.skipped["c"] = "2"
        choices.ignored.insert("d")
        let later = now.addingTimeInterval(2 * 86_400)
        #expect(choices.counts(now: later) == (never: 1, skipped: 1, snoozed: 1))
        choices.prune(now: later)
        #expect(Array(choices.snoozed.keys) == ["b"])
    }

    @Test func eachKindIsReported() {
        var choices = Choices()
        choices.ignored.insert(update.id)
        #expect(choices.hidden(update, now: now) == .never)
        choices = Choices()
        choices.skipped[update.id] = "2"
        #expect(choices.hidden(update, now: now) == .skipped)
        choices.skipped[update.id] = "1.5"
        #expect(choices.hidden(update, now: now) == nil)
    }
}

@Suite struct AdoptPolicyTests {
    private func item(_ name: String, id: String?, updatesItself: Bool? = false) -> Adoptable {
        Adoptable(name: name, path: "/Applications/\(name).app", token: name.lowercased(), installed: "1", latest: "1",
                  method: .adopt, bundleID: id, updatesItself: updatesItself)
    }

    @Test func builtInExceptionsAreNeverOffered() {
        let items = [item("Vehla", id: "com.kc.ibuhs.Vehla"), item("Microsoft Teams", id: "com.microsoft.teams2"),
                     item("BetterTouchTool", id: "com.hegenberg.bettertouchtool"), item("Keychron Assistant", id: "com.keychron.assist"),
                     item("Safari Technology Preview", id: nil), item("Rectangle", id: "com.knollsoft.Rectangle")]
        var rules = AppRules()
        rules.showSelfUpdating = true
        #expect(AdoptPolicy.visible(items, rules: rules).map(\.name) == ["Rectangle"])
        #expect(AdoptPolicy.exception(bundleID: "com.kc.ibuhs.Vehla", name: "x")?.reason.isEmpty == false)
        // An identifier on record wins over a name that happens to match.
        #expect(AdoptPolicy.exception(bundleID: "com.someone.vehla-clone", name: "Vehla") == nil)
    }

    @Test func neverAdoptIsRemembered() {
        var rules = AppRules()
        rules.neverAdopt = ["com.knollsoft.Rectangle", "/Applications/Old.app"]
        let items = [item("Rectangle", id: "com.knollsoft.Rectangle"), item("Old", id: nil), item("Other", id: "com.x.other")]
        #expect(AdoptPolicy.visible(items, rules: rules).map(\.name) == ["Other"])
        #expect(AdoptPolicy.hiddenBecause(items[0], rules: rules) == .never)
    }

    @Test func appsThatUpdateThemselvesOnlyWhenAsked() {
        let items = [item("Self", id: "com.x.self", updatesItself: true), item("Plain", id: "com.x.plain"),
                     item("Old report", id: "com.x.old", updatesItself: nil)]
        var rules = AppRules()
        #expect(AdoptPolicy.visible(items, rules: rules).map(\.name) == ["Plain", "Old report"])
        rules.showSelfUpdating = true
        #expect(AdoptPolicy.visible(items, rules: rules).count == 3)
    }

    @Test func theOfferRecordsTheAppAndWhetherItUpdatesItself() throws {
        let cask = Cask(token: "rectangle", version: "0.80", homepage: nil, selfUpdates: false, sameApp: true,
                        targets: ["/Applications/Rectangle.app"])
        let app = InstalledApp(path: "/Applications/Rectangle.app", name: "Rectangle", bundleID: "com.knollsoft.Rectangle",
                               version: "0.80", build: "80", feed: URL(string: "https://x.example/appcast.xml"))
        let offer = try #require(Adoptable.offer(cask, for: app))
        #expect(offer.bundleID == "com.knollsoft.Rectangle" && offer.updatesItself == true && offer.ruleKey == "com.knollsoft.Rectangle")
        #expect(offer.asUpdate.bundleID == "com.knollsoft.Rectangle")
        var vehla = app
        vehla.bundleID = "com.kc.ibuhs.Vehla"
        #expect(Adoptable.offer(cask, for: vehla) == nil)
    }
}

@Suite struct ManualSourceTests {
    @Test func readsEachKind() throws {
        #expect(try ManualSource.parse(" https://pro.dockdoor.net/appcast.xml ").get()
                == .appcast(URL(string: "https://pro.dockdoor.net/appcast.xml")!))
        #expect(try ManualSource.parse("https://github.com/ejbills/DockDoor/releases").get() == .github(owner: "ejbills", repo: "DockDoor"))
        #expect(try ManualSource.parse("ejbills/DockDoor.git").get() == .github(owner: "ejbills", repo: "DockDoor"))
        #expect(try ManualSource.parse("DockDoor").get() == .cask("dockdoor"))
        #expect(try ManualSource.parse("font-fira-code@2").get() == .cask("font-fira-code@2"))
    }

    @Test(arguments: [("", ManualSource.ParseError.empty), ("http://x.example/feed.xml", .notHTTPS),
                      ("ftp://x.example/feed", .notHTTPS), ("file:///etc/passwd", .notHTTPS),
                      ("javascript://alert(1)", .notHTTPS), ("https://user:pw@x.example/f", .badAddress),
                      ("https://localhost/f", .badAddress), ("https://github.com/only", .badAddress),
                      ("rm -rf", .badAddress), ("../x", .badName), ("-rf", .badName), ("a;b", .badName),
                      ("a/b/c", .badName), ("$(x)", .badName), ("o/..", .badName)])
    func refuses(text: String, error: ManualSource.ParseError) {
        #expect(ManualSource.parse(text) == .failure(error))
        #expect(!error.message.isEmpty)
    }

    @Test func survivesSavingAndLoading() throws {
        let sources: [String: ManualSource] = ["a": .appcast(URL(string: "https://x.example/a.xml")!),
                                               "b": .github(owner: "o", repo: "r"), "c": .cask("c")]
        let data = try JSONEncoder().encode(sources)
        #expect(try JSONDecoder().decode([String: ManualSource].self, from: data) == sources)
        #expect(sources.values.filter(\.isFeed).count == 2)
    }
}

@Suite struct QuickRefreshTests {
    private func row(_ name: String, _ source: UpdateSource, installed: String = "1", latest: String = "2",
                     path: String? = nil) -> Update {
        let action: UpdateAction = source == .npm ? .npmInstall(name: name)
            : (source == .brewFormula || source == .brewCask) ? .brewUpgrade(name: name, cask: source == .brewCask)
            : .openApp(path: path ?? "/x.app")
        return Update(name: name, installed: installed, latest: latest, source: source, action: action, appPath: path)
    }

    private let previous: [Update] = [
        Update(name: "wget", installed: "1", latest: "2", source: .brewFormula, action: .brewUpgrade(name: "wget", cask: false)),
        Update(name: "typescript", installed: "5.4", latest: "5.6", source: .npm, action: .npmInstall(name: "typescript")),
        Update(name: "Same", installed: "1.0", latest: "2.0", source: .sparkle, action: .openApp(path: "/A/Same.app"), appPath: "/A/Same.app"),
        Update(name: "Done", installed: "1.0", latest: "2.0", source: .sparkle, action: .openApp(path: "/A/Done.app"), appPath: "/A/Done.app"),
        Update(name: "Partly", installed: "1.0", latest: "3.0", source: .appStore, action: .openApp(path: "/A/Partly.app"), appPath: "/A/Partly.app"),
        Update(name: "Gone", installed: "1.0", latest: "2.0", source: .electron, action: .openApp(path: "/A/Gone.app"), appPath: "/A/Gone.app"),
    ]

    private func installed(_ path: String) -> InstalledApp? {
        let versions = ["/A/Same.app": "1.0", "/A/Done.app": "2.0", "/A/Partly.app": "2.0"]
        return versions[path].map { InstalledApp(path: path, name: "x", bundleID: "x", version: $0, build: "") }
    }

    @Test func dropsWhatWasUpdatedElsewhere() {
        let fresh = Results.refresh(previous, brew: [], npm: [], caskApps: [:], app: installed)
        #expect(fresh.map(\.name) == ["Partly", "Same"])
        #expect(fresh.first { $0.name == "Partly" }?.installed == "2.0")
    }

    @Test func aSourceThatCouldNotBeAskedKeepsItsRows() {
        let fresh = Results.refresh(previous, brew: nil, npm: nil, caskApps: [:], app: installed)
        #expect(Set(fresh.map(\.name)) == ["wget", "typescript", "Partly", "Same"])
    }

    @Test func newRowsFromHomebrewAndNpmAppear() {
        let brew = [row("jq", .brewFormula)], npm = [row("pnpm", .npm)]
        let fresh = Results.refresh(previous, brew: brew, npm: npm, caskApps: [:], app: installed)
        #expect(Set(fresh.map(\.name)) == ["jq", "pnpm", "Partly", "Same"])
    }

    @Test func aCaskRowStillCoversItsApp() {
        let cask = row("same", .brewCask, path: "/A/Same.app")
        let fresh = Results.refresh(previous, brew: [cask], npm: [], caskApps: [:], app: installed)
        #expect(fresh.filter { $0.appPath == "/A/Same.app" }.map(\.source) == [.brewCask])
    }

    @Test func brewOutputThatIsNotAListIsAFailureNotNothing() {
        #expect(Parsers.brewOutdatedChecked(Data()) == nil)
        #expect(Parsers.brewOutdatedChecked(Data("Error: no".utf8)) == nil)
        #expect(Parsers.brewOutdatedChecked(Data(#"{"formulae":[],"casks":[]}"#.utf8)) == [])
    }
}

@Suite struct SaveTests {
    private func decode(_ json: String) throws -> UpdaterSave {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(UpdaterSave.self, from: Data(json.utf8))
    }

    /// What Updater 1.3.0 wrote.
    private let old = #"""
    {"announced":["npm:typescript@5.6.0"],
     "choices":{"ignored":["npm:left-pad"],"skipped":{"/Applications/Zed.app":"0.150"}},
     "report":{"appCount":120,"date":"2026-12-05T10:00:00Z","problems":[],"unknown":["Thing"],
       "adoptable":[{"installed":"1","latest":"1","method":"adopt","name":"Rectangle","path":"/Applications/Rectangle.app","token":"rectangle"}],
       "updates":[{"action":{"npmInstall":{"name":"typescript"}},"critical":false,"installed":"5.4.0","latest":"5.6.0","name":"typescript","source":"npm"}]},
     "settings":{"activities":{"enabled":true,"newUpdates":false,"progress":true},"everyHours":12,
       "sources":{"appStore":true,"homebrew":true,"npm":false,"online":true}}}
    """#

    @Test func aSaveFromTheLastVersionKeepsEverything() throws {
        let save = try decode(old)
        #expect(save.settings.everyHours == 12 && !save.settings.sources.npm && !save.settings.activities.newUpdates)
        #expect(save.choices.ignored == ["npm:left-pad"] && save.choices.skipped["/Applications/Zed.app"] == "0.150")
        #expect(save.choices.snoozed.isEmpty && save.rules == AppRules())
        #expect(save.report?.updates.first?.name == "typescript" && save.report?.updates.first?.bundleID == nil)
        #expect(save.report?.adoptable?.first?.bundleID == nil && save.report?.feedApps == nil)
        #expect(save.announced.count == 1)
    }

    @Test func oneDamagedPartCostsOnlyThatPart() throws {
        let save = try decode(#"""
        {"settings":{"everyHours":"often","sources":{"homebrew":false}},"choices":{"ignored":"x","snoozed":{"a":"2030-01-01T00:00:00Z"}},
         "rules":{"betas":["com.x.a"],"sources":{"com.x.b":{"nonsense":{}}}},"report":{"updates":7}}
        """#)
        #expect(save.settings.everyHours == 6)
        #expect(save.choices.ignored.isEmpty && save.choices.snoozed.count == 1)
        #expect(save.rules.betas == ["com.x.a"] && save.rules.sources.isEmpty)
        #expect(save.report == nil)
        #expect(try decode("{}").settings == UpdaterSettings())
    }

    @Test func theNewSaveRoundTrips() throws {
        var rules = AppRules()
        rules.betas = ["com.x.a"]; rules.neverAdopt = ["com.x.b"]; rules.showSelfUpdating = true
        rules.sources = ["com.x.c": .github(owner: "o", repo: "r")]
        var choices = Choices()
        choices.snooze("id", .week, now: Date(timeIntervalSince1970: 2_000_000_000))
        let save = UpdaterSave(settings: UpdaterSettings(), choices: choices, rules: rules, report: nil, announced: [])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let back = try decode(String(decoding: try encoder.encode(save), as: UTF8.self))
        #expect(back.rules == rules && back.choices == choices)
    }

    /// Reads a real updater.json when one is named, to check this version loads it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["UPDATER_SAVE"] != nil))
    func aRealSaveLoads() throws {
        let path = try #require(ProcessInfo.processInfo.environment["UPDATER_SAVE"])
        let save = try decode(String(contentsOfFile: path, encoding: .utf8))
        #expect(save.report != nil)
    }
}

/// Against the real services. Run with UPDATER_LIVE=1; skipped otherwise so the suite works offline.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["UPDATER_LIVE"] != nil))
struct LiveSourceTests {
    private let app = InstalledApp(path: "/Applications/DockDoor.app", name: "DockDoor", bundleID: "com.ethanbills.DockDoor",
                                   version: "1.0", build: "1")

    @Test func goodSourcesWork() async {
        let feed = await Scanner().test(.appcast(URL(string: "https://pro.dockdoor.net/appcast.xml")!), for: app)
        // Whatever the newest is today: a real version number, not the beta channel's.
        guard case .works(let latest) = feed else { Issue.record("\(feed)"); return }
        #expect(Version.compare(latest, "1.9.4") != .orderedAscending && !Version.isPrerelease(latest), "\(latest)")
        let github = await Scanner().test(.github(owner: "ejbills", repo: "DockDoor"), for: app)
        guard case .works = github else { Issue.record("\(github)"); return }
        let cask = await Scanner().test(.cask("dockdoor"), for: app)
        guard case .works = cask else { Issue.record("\(cask)"); return }
    }

    @Test func aFeedServedAsAWholePartialAnswerReads() async {
        let app = InstalledApp(path: "/Applications/NotchNook Pro.app", name: "NotchNook Pro", bundleID: "com.getnotchnook.NotchNookPro", version: "2.0.0", build: "1")
        let result = await Scanner().test(.appcast(URL(string: "https://notchnook-v2-licensing.lo-cafe-public.workers.dev/updates/v2/appcast.xml")!), for: app)
        guard case .works = result else { Issue.record("\(result)"); return }
    }

    @Test func badSourcesAreRefusedWithAReason() async {
        for source: ManualSource in [.appcast(URL(string: "https://example.com/")!), .cask("rectangle"),
                                     .github(owner: "ejbills", repo: "no-such-repo-here")] {
            let result = await Scanner().test(source, for: app)
            guard case .failed(let message) = result, !message.isEmpty else { Issue.record("\(source): \(result)"); continue }
        }
    }

    @Test func quickRefreshKeepsAppRowsAndAsksHomebrew() async throws {
        var previous = ScanReport()
        previous.updates = [Update(name: "Ghost", installed: "1", latest: "2", source: .sparkle,
                                   action: .openApp(path: "/Applications/Ghost-not-here.app"), appPath: "/Applications/Ghost-not-here.app")]
        let fresh = await Scanner().quick(ScanOptions(), previous: previous)
        #expect(fresh.updates.allSatisfy { $0.name != "Ghost" })
        #expect(fresh.date == previous.date)
    }
}

@Suite struct ResponseTests {
    @Test func aPartialAnswerCountsOnlyWhenItIsTheWholeFile() {
        #expect(Scanner.isWholeBody(status: 200, contentRange: nil))
        #expect(Scanner.isWholeBody(status: 206, contentRange: "bytes 0-130910/130911"))
        #expect(!Scanner.isWholeBody(status: 206, contentRange: "bytes 0-999/130911"))
        #expect(!Scanner.isWholeBody(status: 206, contentRange: "bytes 100-130910/130911"))
        #expect(!Scanner.isWholeBody(status: 206, contentRange: "bytes 0-10/*"))
        #expect(!Scanner.isWholeBody(status: 206, contentRange: nil))
        #expect(!Scanner.isWholeBody(status: 304, contentRange: nil))
        #expect(!Scanner.isWholeBody(status: 404, contentRange: nil))
    }
}

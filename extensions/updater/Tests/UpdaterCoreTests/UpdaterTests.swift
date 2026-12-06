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

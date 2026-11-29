import Foundation
import Testing
@testable import AgentApprovalsCore

private func json(_ data: Data) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func commands(_ hooks: [String: Any], _ event: String) -> [String] {
    (hooks[event] as? [[String: Any]] ?? []).flatMap { entry -> [String] in
        if let c = entry["command"] as? String { return [c] }
        return (entry["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
    }
}

@Suite struct HookSetupTests {
    private let claudeFile = Data(#"""
    {
      "model": "opus",
      "permissions": { "allow": ["Bash(git status)"] },
      "hooks": {
        "PreToolUse": [ { "matcher": "Write|Edit", "hooks": [ { "type": "command", "command": "prettier --write" } ] } ],
        "Notification": [ { "hooks": [ { "type": "command", "command": "say done" } ] } ]
      }
    }
    """#.utf8)

    @Test func startsAFileThatDoesNotExistYet() throws {
        for agent in HookSetup.Agent.allCases {
            let merged = try HookSetup.merge(agent, into: nil)
            #expect(try HookSetup.isConnected(agent, in: merged))
            #expect(!(try HookSetup.isConnected(agent, in: nil)))
        }
        #expect(try json(HookSetup.merge(.cursor, into: nil))["version"] as? Int == 1)
        #expect(try HookSetup.isConnected(.claude, in: HookSetup.merge(.claude, into: Data("  \n".utf8))))
    }

    @Test func keepsEverythingElseInClaudeSettings() throws {
        let merged = try json(HookSetup.merge(.claude, into: claudeFile))
        #expect(merged["model"] as? String == "opus")
        #expect((merged["permissions"] as? [String: Any])?["allow"] as? [String] == ["Bash(git status)"])
        let hooks = try #require(merged["hooks"] as? [String: Any])
        #expect(commands(hooks, "PreToolUse").first == "prettier --write")      // theirs first, untouched
        #expect(commands(hooks, "PreToolUse").last?.hasSuffix("agent-approvals/hook.py") == true)
        #expect(commands(hooks, "Notification") == ["say done"])
        #expect((hooks["PreToolUse"] as? [[String: Any]])?.first?["matcher"] as? String == "Write|Edit")
    }

    @Test func settingUpTwiceChangesNothing() throws {
        for agent in HookSetup.Agent.allCases {
            let once = try HookSetup.merge(agent, into: agent == .claude ? claudeFile : nil)
            #expect(try HookSetup.merge(agent, into: once) == once)
        }
    }

    @Test func removeTakesOutOnlyOurs() throws {
        let removed = try json(HookSetup.remove(.claude, from: HookSetup.merge(.claude, into: claudeFile)))
        let hooks = try #require(removed["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == ["PreToolUse", "Notification"])
        #expect(commands(hooks, "PreToolUse") == ["prettier --write"])
        #expect(removed["model"] as? String == "opus")
        // With nothing else left, the empty hooks block goes too.
        #expect(try json(HookSetup.remove(.claude, from: HookSetup.merge(.claude, into: nil))).isEmpty)
        #expect(try HookSetup.remove(.claude, from: nil).isEmpty)
    }

    @Test func keepsTheUsersOwnCursorHooks() throws {
        let file = Data(#"{"version":1,"hooks":{"afterFileEdit":[{"command":"./hooks/format.sh"}],"beforeShellExecution":[{"command":"./hooks/audit.sh","matcher":"curl"}]}}"#.utf8)
        let merged = try json(HookSetup.merge(.cursor, into: file))
        let hooks = try #require(merged["hooks"] as? [String: Any])
        #expect(commands(hooks, "afterFileEdit") == ["./hooks/format.sh"])
        #expect(commands(hooks, "beforeShellExecution").first == "./hooks/audit.sh")
        #expect(commands(hooks, "beforeShellExecution").last?.hasSuffix("hook.py cursor") == true)
        let removed = try json(HookSetup.remove(.cursor, from: try HookSetup.merge(.cursor, into: file)))
        #expect(commands(try #require(removed["hooks"] as? [String: Any]), "beforeShellExecution") == ["./hooks/audit.sh"])
    }

    @Test func leavesAFileItCannotReadAlone() {
        let withComments = Data("{ // my settings\n \"model\": \"opus\" }".utf8)
        #expect(throws: HookSetup.SetupError.self) { try HookSetup.merge(.claude, into: withComments) }
        #expect(throws: HookSetup.SetupError.self) { try HookSetup.merge(.cursor, into: Data("[1,2]".utf8)) }
    }

    @Test func backsUpTheOriginalOnceAndKeepsPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hooksetup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("settings.json").path
        try claudeFile.write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)

        let backup = try HookSetup.rewrite(path) { try HookSetup.merge(.claude, into: $0) }
        #expect(backup == path + ".before-vehla")
        #expect(FileManager.default.contents(atPath: path + ".before-vehla") == claudeFile)
        #expect((try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) == 0o600)
        // Setting up again is a no-op; removing doesn't replace the original copy.
        #expect(try HookSetup.rewrite(path) { try HookSetup.merge(.claude, into: $0) } == nil)
        _ = try HookSetup.rewrite(path) { try HookSetup.remove(.claude, from: $0) }
        #expect(FileManager.default.contents(atPath: path + ".before-vehla") == claudeFile)
        #expect(!(try HookSetup.isConnected(.claude, in: FileManager.default.contents(atPath: path))))

        // A file that didn't exist gets created, with no backup.
        let fresh = dir.appendingPathComponent("new/hooks.json").path
        #expect(try HookSetup.rewrite(fresh) { try HookSetup.merge(.cursor, into: $0) } == nil)
        #expect(try HookSetup.isConnected(.cursor, in: FileManager.default.contents(atPath: fresh)))
    }

    @Test func recognisesTheCursorFileMadeEarlier() throws {
        // The exact file written by hand earlier counts as connected, and setting up again leaves it unchanged.
        let earlier = Data(HookInstaller.cursorSnippet().utf8)
        #expect(try HookSetup.isConnected(.cursor, in: earlier))
        #expect(try json(HookSetup.merge(.cursor, into: earlier)) as NSDictionary == json(earlier) as NSDictionary)
    }
}

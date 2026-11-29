import Foundation
import Testing
@testable import AgentApprovalsCore

private func codex(_ fields: String) -> HookEvent? {
    HookEvent.parse(Data(#"{"session_id":"x1","transcript_path":"/t.jsonl","cwd":"/Users/me/Code/api","model":"gpt-5","turn_id":"t1","vehla_agent":"codex",\#(fields)}"#.utf8))
}

@Suite struct CodexTests {
    @Test func aShellRequestLooksLikeClaudeCodesButIsMarkedCodex() throws {
        let e = try #require(codex(#""hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"git push --force","description":null}"#))
        #expect(e.source == .codex && e.isBlocking && e.project == "api" && e.command == "git push --force")
        #expect(e.transcriptPath == nil)
        #expect(RiskAssessor.assess(e) == .high)
        // The reply is Claude Code's format, which Codex uses too.
        let reply = try #require(HookResponse.render(.allow, for: e))
        let decision = ((try JSONSerialization.jsonObject(with: reply) as? [String: Any])?["hookSpecificOutput"] as? [String: Any])
        #expect(decision?["hookEventName"] as? String == "PermissionRequest")
        #expect((decision?["decision"] as? [String: Any])?["behavior"] as? String == "allow")
    }

    @Test func aPatchIsAnEditNotAShellCommand() throws {
        let patch = "*** Begin Patch\n*** Update File: Sources/App.swift\n@@\n-  rm -rf build\n+  clean()\n*** End Patch"
        let body = String(data: try JSONSerialization.data(withJSONObject: ["command": patch]), encoding: .utf8)!
        let e = try #require(codex(#""hook_event_name":"PermissionRequest","tool_name":"apply_patch","tool_input":\#(body)"#))
        #expect(e.toolName == "Edit" && e.command == nil && e.filePath == "Sources/App.swift")
        #expect(RiskAssessor.assess(e) == .medium)          // an edit, not "rm -rf"
        #expect(ActivityText.describe(e) == "Editing App.swift")
        #expect(CodexPatch.files(in: "*** Add File: a.txt\n*** Delete File: b.txt\nnoise") == ["a.txt", "b.txt"])
    }

    @Test func claudeCodeIsNotMistakenForCodex() throws {
        let e = try #require(HookEvent.parse(Data(#"{"session_id":"s","hook_event_name":"PermissionRequest","tool_name":"apply_patch","tool_input":{"command":"ls"}}"#.utf8)))
        #expect(e.source == .claude && e.toolName == "apply_patch" && e.command == "ls")
    }

    @Test func setupWritesCodexHooksAndKeepsTheUsersOwn() throws {
        let theirs = Data(#"{"hooks":{"PreToolUse":[{"matcher":"^Bash$","hooks":[{"type":"command","command":"./policy.py","timeout":30}]}]}}"#.utf8)
        let merged = try HookSetup.merge(.codex, into: theirs)
        #expect(try HookSetup.isConnected(.codex, in: merged))
        let hooks = try #require((try JSONSerialization.jsonObject(with: merged) as? [String: Any])?["hooks"] as? [String: [[String: Any]]])
        let pre = try #require(hooks["PreToolUse"])
        #expect(pre.first?["matcher"] as? String == "^Bash$" && pre.count == 2)
        let ours = try #require((hooks["PermissionRequest"]?.first?["hooks"] as? [[String: Any]])?.first)
        #expect((ours["command"] as? String)?.hasSuffix("hook.py codex") == true && ours["timeout"] as? Int == 120)
        #expect(try HookSetup.merge(.codex, into: merged) == merged)
        let removed = try JSONSerialization.jsonObject(with: HookSetup.remove(.codex, from: merged)) as? [String: Any]
        #expect(((removed?["hooks"] as? [String: Any])?.keys).map(Set.init) == ["PreToolUse"])
    }
}

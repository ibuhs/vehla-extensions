import Foundation
import Testing
@testable import AgentApprovalsCore

private func cursor(_ event: String, _ extra: String = "") -> HookEvent? {
    let common = #""conversation_id":"c1","generation_id":"g1","cursor_version":"2.0","workspace_roots":["/Users/me/Code/shop"],"user_email":null,"transcript_path":"/x.txt","hook_event_name":""#
    return HookEvent.parse(Data("{\(common)\(event)\"\(extra.isEmpty ? "" : ",\(extra)")}".utf8))
}

@Suite struct CursorEventTests {
    @Test func aShellCommandWaitsForApproval() throws {
        let e = try #require(cursor("beforeShellExecution", #""command":"rm -rf build","cwd":"/Users/me/Code/shop/app","sandbox":false"#))
        #expect(e.source == .cursor && e.cursorEvent == "beforeShellExecution")
        #expect(e.name == "PermissionRequest" && e.isBlocking)
        #expect(e.sessionID == "c1" && e.project == "app" && e.toolName == "Shell")
        #expect(e.command == "rm -rf build")
        #expect(e.transcriptPath == nil)
        #expect(RiskAssessor.assess(e) == .high)
        #expect(ActivityText.describe(e) == "Running rm -rf build")
    }

    @Test func anMCPCallIsReviewedButItsLaunchCommandIsNotTreatedAsACommand() throws {
        let e = try #require(cursor("beforeMCPExecution", #""tool_name":"create_issue","tool_input":"{\"title\":\"x\"}","mcp_server_name":"github","command":"rm -rf /tmp/x""#))
        #expect(e.isBlocking && e.toolName == "MCP:create_issue")
        #expect(e.command == nil)
        #expect(RiskAssessor.assess(e) == .medium)
        #expect(RiskAssessor.summarize(e).detail == "github · create_issue")
        #expect(e.project == "shop")
    }

    @Test func promptsToolsAndLifecycleMapOntoTheSameSessions() throws {
        var book = SessionBook()
        let t = Date(timeIntervalSince1970: 1000)
        book.apply(try #require(cursor("sessionStart", #""session_id":"c1","composer_mode":"agent""#)), now: t)
        book.apply(try #require(cursor("beforeSubmitPrompt", #""prompt":"Fix checkout totals\nmore","attachments":[]"#)), now: t)
        let tool = try #require(cursor("postToolUse", #""tool_name":"Write","tool_input":{"file_path":"/Users/me/Code/shop/Cart.swift"},"cwd":"/Users/me/Code/shop""#))
        book.apply(tool, now: t)
        let s = try #require(book.sessions["c1"])
        #expect(s.source == .cursor && s.state == .working && s.task == "Fix checkout totals")
        #expect(s.activity == "Editing Cart.swift")
        #expect(book.apply(try #require(cursor("stop", #""status":"completed","loop_count":0"#)), now: t))
        book.apply(try #require(cursor("sessionEnd", #""session_id":"c1","reason":"user_close""#)), now: t)
        #expect(book.sessions.isEmpty && book.recent.first?.source == .cursor)
    }

    @Test func repliesInCursorsFormat() throws {
        let e = try #require(cursor("beforeShellExecution", #""command":"ls""#))
        let allow = try #require(HookResponse.render(.allow, for: e))
        #expect((try JSONSerialization.jsonObject(with: allow) as? [String: String]) == ["permission": "allow"])
        let deny = try #require(HookResponse.render(.deny("No thanks"), for: e))
        #expect((try JSONSerialization.jsonObject(with: deny) as? [String: String])
                == ["permission": "deny", "user_message": "No thanks", "agent_message": "No thanks"])
        #expect(HookResponse.render(nil, for: e) == nil)
        #expect(HookResponse.render(.allow, for: try #require(cursor("stop"))) == nil)
    }

    @Test func claudeCodeEventsAreUnchanged() throws {
        let e = try #require(HookEvent.parse(Data(#"{"session_id":"s","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"},"transcript_path":"/t.jsonl"}"#.utf8)))
        #expect(e.source == .claude && e.cursorEvent == nil && e.transcriptPath == "/t.jsonl" && e.toolName == "Bash")
    }

    @Test func alwaysAllowStaysWithinOneCursorConversation() throws {
        var rules = AllowRules()
        rules.add(try #require(cursor("beforeShellExecution", #""command":"git status""#)))
        #expect(rules.allows(try #require(cursor("beforeShellExecution", #""command":"git status -sb""#))))
        let other = try #require(HookEvent.parse(Data(#"{"conversation_id":"c2","cursor_version":"2","hook_event_name":"beforeShellExecution","command":"git status"}"#.utf8)))
        #expect(!rules.allows(other))
    }

    @Test func hooksFileIsValidAndUsesCursorMode() throws {
        let obj = try #require(JSONSerialization.jsonObject(with: Data(HookInstaller.cursorSnippet().utf8)) as? [String: Any])
        #expect(obj["version"] as? Int == 1)
        let hooks = try #require(obj["hooks"] as? [String: [[String: Any]]])
        for name in ["beforeShellExecution", "beforeMCPExecution", "sessionStart", "beforeSubmitPrompt", "postToolUse", "stop", "sessionEnd"] {
            let command = try #require(hooks[name]?.first?["command"] as? String)
            #expect(command.hasSuffix("hook.py cursor"))
        }
        #expect(hooks["beforeShellExecution"]?.first?["timeout"] as? Int == 120)
    }
}

import Foundation
import Testing
@testable import AgentApprovalsCore

private func antigravity(_ event: String, _ extra: String = "") -> HookEvent? {
    HookEvent.parse(Data(#"{"vehla_agent":"antigravity","hook_event_name":"\#(event)","conversationId":"g1","workspacePaths":["/Users/me/Code/shop"],"transcriptPath":"/t.jsonl","modelName":"m","lastUserInput":"Fix the cart\nplease"\#(extra.isEmpty ? "" : ",")\#(extra)}"#.utf8))
}

@Suite struct AntigravityTests {
    @Test func aCommandWaitsForApproval() throws {
        let e = try #require(antigravity("PreToolUse", #""toolCall":{"name":"run_command","args":{"CommandLine":"rm -rf dist","Cwd":"/Users/me/Code/shop/web","WaitMsBeforeAsync":5000}},"stepIdx":2"#))
        #expect(e.source == .antigravity && e.isBlocking && e.sessionID == "g1")
        #expect(e.toolName == "Shell" && e.command == "rm -rf dist" && e.project == "web" && e.transcriptPath == nil)
        #expect(RiskAssessor.assess(e) == .high)
    }

    @Test func filesPromptsAndStopsMapOntoSessions() throws {
        var book = SessionBook()
        let t = Date(timeIntervalSince1970: 1000)
        book.apply(try #require(antigravity("PreInvocation", #""invocationNum":0,"initialNumSteps":0"#)), now: t)
        #expect(book.sessions["g1"]?.state == .working && book.sessions["g1"]?.task == "Fix the cart")
        book.apply(try #require(antigravity("PostToolUse", #""toolCall":{"name":"replace_file_content","args":{"TargetFile":"/Users/me/Code/shop/Cart.ts"}},"error":"""#)), now: t)
        #expect(book.sessions["g1"]?.activity == "Editing Cart.ts" && book.sessions["g1"]?.source == .antigravity)
        #expect(!book.apply(try #require(antigravity("Stop", #""fullyIdle":false"#)), now: t))
        #expect(book.sessions["g1"]?.state == .working)
        #expect(book.apply(try #require(antigravity("Stop", #""fullyIdle":true,"terminationReason":"model_stop""#)), now: t))
        #expect(book.sessions["g1"]?.state == .idle)
    }

    @Test func repliesInItsOwnWords() throws {
        let e = try #require(antigravity("PreToolUse", #""toolCall":{"name":"run_command","args":{"CommandLine":"ls"}}"#))
        let allow = try #require(HookResponse.render(.allow, for: e))
        #expect(try JSONSerialization.jsonObject(with: allow) as? [String: String] == ["decision": "auto_approve"])
        let deny = try #require(HookResponse.render(.deny("No"), for: e))
        #expect(try JSONSerialization.jsonObject(with: deny) as? [String: String] == ["decision": "deny", "reason": "No"])
        #expect(HookResponse.render(nil, for: e) == nil)
    }

    @Test func setupAddsOneNamedEntryBesideOthers() throws {
        let theirs = Data(#"{"safety-gate":{"enabled":false,"PreToolUse":[{"matcher":"*","hooks":[{"command":"./gate.sh"}]}]}}"#.utf8)
        #expect(!(try HookSetup.isConnected(.antigravity, in: theirs)))
        let merged = try HookSetup.merge(.antigravity, into: theirs)
        #expect(try HookSetup.isConnected(.antigravity, in: merged))
        #expect(try HookSetup.merge(.antigravity, into: merged) == merged)
        let object = try #require(try JSONSerialization.jsonObject(with: merged) as? [String: Any])
        #expect(Set(object.keys) == ["safety-gate", "vehla-notch"])
        #expect((object["safety-gate"] as? [String: Any])?["enabled"] as? Bool == false)
        let ours = try #require(object["vehla-notch"] as? [String: Any])
        let pre = try #require((ours["PreToolUse"] as? [[String: Any]])?.first)
        #expect(pre["matcher"] as? String == "run_command")
        let handler = try #require((pre["hooks"] as? [[String: Any]])?.first)
        #expect((handler["command"] as? String)?.hasSuffix("hook.py antigravity PreToolUse") == true && handler["timeout"] as? Int == 120)
        // The other events list handlers directly.
        #expect((ours["Stop"] as? [[String: Any]])?.first?["command"] as? String != nil)
        let removed = try #require(try JSONSerialization.jsonObject(with: HookSetup.remove(.antigravity, from: merged)) as? [String: Any])
        #expect(Set(removed.keys) == ["safety-gate"])
        #expect(try HookSetup.isConnected(.antigravity, in: HookSetup.merge(.antigravity, into: nil)))
    }
}

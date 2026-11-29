import Foundation
import Testing
@testable import AgentApprovalsCore

@Suite struct RunningTests {
    private func event(_ json: String) -> HookEvent { HookEvent.parse(Data(json.utf8))! }

    @Test func showsTheMostRecentlyActiveAgentAndWhatItIsDoing() throws {
        var book = SessionBook()
        let t = Date(timeIntervalSince1970: 1000)
        #expect(RunningStatus.make(book.running(now: t)) == nil)
        book.apply(event(#"{"session_id":"a","hook_event_name":"UserPromptSubmit","cwd":"/p/api","prompt":"Add rate limiting"}"#), now: t)
        var status = try #require(RunningStatus.make(book.running(now: t)))
        #expect(status.title == "api · Add rate limiting" && status.detail == nil && status.since == t)
        book.apply(event(#"{"session_id":"a","hook_event_name":"PreToolUse","cwd":"/p/api","tool_name":"Edit","tool_input":{"file_path":"/p/api/Limiter.swift"}}"#), now: t.addingTimeInterval(5))
        #expect(RunningStatus.make(book.running(now: t))?.title == "api · Editing Limiter.swift")
        book.apply(event(#"{"conversation_id":"c","cursor_version":"2","hook_event_name":"beforeSubmitPrompt","workspace_roots":["/p/web"],"prompt":"Fix nav"}"#), now: t.addingTimeInterval(9))
        status = try #require(RunningStatus.make(book.running(now: t.addingTimeInterval(9))))
        #expect(status.title == "web (Cursor) · Fix nav" && status.detail == "+1 more agent")
    }

    @Test func stopsWhenTheAgentStopsOrGoesQuiet() {
        var book = SessionBook()
        let t = Date(timeIntervalSince1970: 1000)
        book.apply(event(#"{"session_id":"a","hook_event_name":"UserPromptSubmit","cwd":"/p/api","prompt":"x"}"#), now: t)
        #expect(book.running(now: t.addingTimeInterval(599)).count == 1)
        #expect(book.running(now: t.addingTimeInterval(601)).isEmpty)     // crashed or closed without a word
        book.apply(event(#"{"session_id":"a","hook_event_name":"Stop","cwd":"/p/api"}"#), now: t)
        #expect(book.running(now: t).isEmpty)
    }
}

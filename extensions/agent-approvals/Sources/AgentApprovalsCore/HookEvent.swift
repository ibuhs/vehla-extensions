import Foundation

/// A loosely typed JSON value; hook payloads carry arbitrary tool input.
public enum JSONValue: Decodable, Sendable, Equatable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .null }
    }

    public var stringValue: String? { if case .string(let s) = self { return s } else { return nil } }
}

/// Which agent sent an event.
public enum AgentSource: String, Sendable, Equatable {
    case claude, cursor, codex, antigravity

    public var name: String {
        switch self {
        case .claude: return "Claude Code"
        case .cursor: return "Cursor"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }
}

/// The JSON a hook receives on stdin, relayed unchanged by the hook script. Cursor's events are translated into
/// the same shape as Claude Code's (`name` is always a Claude Code event name), so the rest of the extension
/// treats both agents alike; `cursorEvent` keeps Cursor's own name for the reply.
public struct HookEvent: Decodable, Sendable {
    public let sessionID: String
    public let name: String
    public let source: AgentSource
    /// Cursor's event name (e.g. `beforeShellExecution`); nil for Claude Code.
    public let cursorEvent: String?
    public let cwd: String?
    public let toolName: String?
    public let toolInput: [String: JSONValue]
    public let message: String?
    public let prompt: String?
    public let transcriptPath: String?

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id", name = "hook_event_name", cwd
        case toolName = "tool_name", toolInput = "tool_input", message, prompt
        case transcriptPath = "transcript_path"
        // Cursor
        case cursorVersion = "cursor_version", conversationID = "conversation_id", workspaceRoots = "workspace_roots"
        case mcpServer = "mcp_server_name", command, filePath = "file_path"
        // Added by the relay script (`hook.py codex`): Codex's payload otherwise looks like Claude Code's.
        case relayAgent = "vehla_agent"
        // Antigravity
        case conversationId, workspacePaths, toolCall, lastUserInput, invocationNum, fullyIdle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if (try? c.decode(String.self, forKey: .relayAgent)) == "antigravity" {
            self = Self.antigravity(c)
            return
        }
        if c.contains(.cursorVersion) || c.contains(.conversationID) {
            self = Self.cursor(c)
            return
        }
        let codex = (try? c.decode(String.self, forKey: .relayAgent)) == "codex"
        var tool = try? c.decode(String.self, forKey: .toolName)
        var input = (try? c.decode([String: JSONValue].self, forKey: .toolInput)) ?? [:]
        if codex, tool == "apply_patch" {
            // Codex sends file edits as a patch in `command`; it is an edit, not something run in a shell.
            let patch = input["command"]?.stringValue ?? ""
            tool = "Edit"
            input = CodexPatch.files(in: patch).first.map { ["file_path": .string($0)] } ?? [:]
        }
        self.init(
            sessionID: (try? c.decode(String.self, forKey: .sessionID)) ?? "unknown",
            name: (try? c.decode(String.self, forKey: .name)) ?? "",
            cwd: try? c.decode(String.self, forKey: .cwd),
            toolName: tool,
            toolInput: input,
            message: try? c.decode(String.self, forKey: .message),
            prompt: try? c.decode(String.self, forKey: .prompt),
            // Codex says its transcript format isn't stable, so it isn't read for counts.
            transcriptPath: codex ? nil : try? c.decode(String.self, forKey: .transcriptPath),
            source: codex ? .codex : .claude)
    }

    /// Cursor's payload, mapped onto Claude Code's events: a shell command or MCP call waiting for approval
    /// becomes a `PermissionRequest`, a prompt `UserPromptSubmit`, a finished tool `PostToolUse`.
    private static func cursor(_ c: KeyedDecodingContainer<CodingKeys>) -> HookEvent {
        let event = (try? c.decode(String.self, forKey: .name)) ?? ""
        var input = (try? c.decode([String: JSONValue].self, forKey: .toolInput)) ?? [:]
        var tool = try? c.decode(String.self, forKey: .toolName)
        var message: String?
        let mapped: String
        switch event {
        case "sessionStart": mapped = "SessionStart"
        case "sessionEnd": mapped = "SessionEnd"
        case "beforeSubmitPrompt": mapped = "UserPromptSubmit"
        case "stop": mapped = "Stop"
        case "postToolUse", "afterFileEdit", "afterShellExecution": mapped = "PostToolUse"
        case "beforeShellExecution":
            mapped = "PermissionRequest"
            tool = "Shell"
            if let command = try? c.decode(String.self, forKey: .command) { input["command"] = .string(command) }
        case "beforeMCPExecution":
            mapped = "PermissionRequest"
            let server = (try? c.decode(String.self, forKey: .mcpServer)) ?? "MCP"
            let name = tool ?? "tool"
            tool = "MCP:\(name)"
            // `command` here is the server's launch command, not something to run, so it is not kept.
            input = ["server": .string(server)]
            message = "\(server) · \(name)"
        default: mapped = event
        }
        if event == "afterFileEdit", tool == nil { tool = "Write" }
        if event == "afterShellExecution", tool == nil {
            tool = "Shell"
            if let command = try? c.decode(String.self, forKey: .command) { input["command"] = .string(command) }
        }
        if input["file_path"] == nil, let path = try? c.decode(String.self, forKey: .filePath) { input["file_path"] = .string(path) }
        return HookEvent(
            sessionID: (try? c.decode(String.self, forKey: .conversationID))
                ?? (try? c.decode(String.self, forKey: .sessionID)) ?? "cursor",
            name: mapped,
            cwd: (try? c.decode(String.self, forKey: .cwd)) ?? (try? c.decode([String].self, forKey: .workspaceRoots))?.first,
            toolName: tool, toolInput: input, message: message,
            prompt: try? c.decode(String.self, forKey: .prompt),
            transcriptPath: nil,   // Cursor's transcripts aren't in Claude Code's format
            source: .cursor, cursorEvent: event)
    }

    /// Antigravity's payload (camelCase, and no event name: the relay adds it). Its tool names and argument keys
    /// are translated, a command about to run becomes a `PermissionRequest`, and the first model call of a turn
    /// the prompt.
    private static func antigravity(_ c: KeyedDecodingContainer<CodingKeys>) -> HookEvent {
        let event = (try? c.decode(String.self, forKey: .name)) ?? ""
        let call = (try? c.decode([String: JSONValue].self, forKey: .toolCall)) ?? [:]
        var args: [String: JSONValue] = [:]
        if case .object(let value)? = call["args"] { args = value }
        let rawTool = call["name"]?.stringValue

        var tool: String?
        var input: [String: JSONValue] = [:]
        func path(_ key: String) { if let value = args[key] { input["file_path"] = value } }
        switch rawTool {
        case "run_command":
            tool = "Shell"
            if let command = args["CommandLine"] { input["command"] = command }
        case "view_file": tool = "Read"; path("AbsolutePath")
        case "write_to_file", "replace_file_content", "multi_replace_file_content": tool = "Edit"; path("TargetFile")
        case "grep_search", "find_by_name", "list_dir": tool = "Grep"
        case "search_web", "read_url_content": tool = "WebSearch"
        case "invoke_subagent": tool = "Task"
        default: tool = rawTool
        }

        let name: String
        switch event {
        case "PreToolUse": name = "PermissionRequest"
        case "PreInvocation": name = (try? c.decode(Int.self, forKey: .invocationNum)) == 0 ? "UserPromptSubmit" : "Invocation"
        // A stop with background work still running isn't the end.
        case "Stop": name = (try? c.decode(Bool.self, forKey: .fullyIdle)) == false ? "Invocation" : "Stop"
        default: name = event
        }
        return HookEvent(
            sessionID: (try? c.decode(String.self, forKey: .conversationId)) ?? "antigravity",
            name: name,
            cwd: args["Cwd"]?.stringValue ?? (try? c.decode([String].self, forKey: .workspacePaths))?.first,
            toolName: tool, toolInput: input,
            prompt: try? c.decode(String.self, forKey: .lastUserInput),
            transcriptPath: nil,   // its own format
            source: .antigravity)
    }

    public init(sessionID: String, name: String, cwd: String? = nil, toolName: String? = nil,
                toolInput: [String: JSONValue] = [:], message: String? = nil,
                prompt: String? = nil, transcriptPath: String? = nil,
                source: AgentSource = .claude, cursorEvent: String? = nil) {
        self.sessionID = sessionID
        self.name = name
        self.source = source
        self.cursorEvent = cursorEvent
        self.cwd = cwd
        self.toolName = toolName
        self.toolInput = toolInput
        self.message = message
        self.prompt = prompt
        self.transcriptPath = transcriptPath
    }

    public static func parse(_ data: Data) -> HookEvent? {
        try? JSONDecoder().decode(HookEvent.self, from: data)
    }

    /// Only a permission request waits for the user; everything else is a notification.
    public var isBlocking: Bool { name == "PermissionRequest" }

    public var command: String? { toolInput["command"]?.stringValue }
    public var filePath: String? { toolInput["file_path"]?.stringValue ?? toolInput["path"]?.stringValue }

    public var project: String {
        guard let cwd, !cwd.isEmpty else { return "Agent" }
        let last = (cwd as NSString).lastPathComponent
        return last.isEmpty ? "Agent" : last
    }
}

/// The files a Codex `apply_patch` touches, from its `*** Add/Update/Delete File:` lines.
public enum CodexPatch {
    public static func files(in patch: String) -> [String] {
        patch.split(whereSeparator: \.isNewline).compactMap { line in
            for prefix in ["*** Update File:", "*** Add File:", "*** Delete File:"] where line.hasPrefix(prefix) {
                let path = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                return path.isEmpty ? nil : path
            }
            return nil
        }
    }
}

public enum HookDecision: Sendable, Equatable {
    case allow
    case deny(String)
}

public enum HookResponse {
    /// The JSON written back to the hook script. `nil` yields no output, so Claude Code
    /// falls back to its normal prompt.
    public static func render(_ decision: HookDecision?, for event: HookEvent) -> Data? {
        guard let decision, event.isBlocking else { return nil }
        if event.source == .cursor {
            // No answer prints nothing here too: the hook script then answers "ask" so Cursor prompts as usual.
            var payload: [String: Any]
            switch decision {
            case .allow: payload = ["permission": "allow"]
            case .deny(let message): payload = ["permission": "deny", "user_message": message, "agent_message": message]
            }
            return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        }
        if event.source == .antigravity {
            // "auto_approve" skips the prompt it would have shown, while your own deny rules still apply.
            var payload: [String: Any]
            switch decision {
            case .allow: payload = ["decision": "auto_approve"]
            case .deny(let message): payload = ["decision": "deny", "reason": message]
            }
            return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        }
        var inner: [String: Any]
        switch decision {
        case .allow: inner = ["behavior": "allow"]
        case .deny(let message): inner = ["behavior": "deny", "message": message]
        }
        let payload: [String: Any] = [
            "hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": inner],
        ]
        return try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }
}

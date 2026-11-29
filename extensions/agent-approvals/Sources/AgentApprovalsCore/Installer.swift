import Foundation

/// The hook script and the Claude Code settings that wire it up.
public enum HookInstaller {
    public static var directory: String { NSHomeDirectory() + "/.vehla/agent-approvals" }
    public static var socketPath: String { directory + "/hook.sock" }
    public static var scriptPath: String { directory + "/hook.py" }

    /// Relays hook stdin to the Notch and prints its answer. If the Notch is off or silent it falls back:
    /// for Claude Code it prints nothing, so Claude Code asks as usual; for Cursor (`hook.py cursor`) it prints
    /// the reply Cursor needs to carry on as usual, since Cursor may block a permission hook that prints nothing.
    public static let script = #"""
    #!/usr/bin/python3
    import json, os, socket, sys

    SOCK = os.environ.get("VEHLA_AGENT_HOOK_SOCK") or os.path.expanduser("~/.vehla/agent-approvals/hook.sock")
    WAIT = float(os.environ.get("VEHLA_AGENT_HOOK_WAIT", "110"))

    AGENT = sys.argv[1] if len(sys.argv) > 1 else "claude"
    CURSOR = AGENT == "cursor"

    ANTIGRAVITY_EVENT = sys.argv[2] if AGENT == "antigravity" and len(sys.argv) > 2 else ""

    def antigravity_fallback():
        # It reads a missing or empty answer as a refusal, so always say something. "ask" shows its own prompt.
        if ANTIGRAVITY_EVENT == "PreToolUse":
            return b'{"decision":"ask"}'
        if ANTIGRAVITY_EVENT == "Stop":
            return b'{"decision":"stop"}'
        return b"{}"

    def fallback(data):
        try:
            name = json.loads(data).get("hook_event_name", "")
        except Exception:
            name = ""
        if name in ("beforeShellExecution", "beforeMCPExecution"):
            return b'{"permission":"ask"}'
        if name == "beforeSubmitPrompt":
            return b'{"continue":true}'
        return b"{}"

    data = sys.stdin.buffer.read()
    if AGENT == "codex":
        # Codex's payload looks like Claude Code's, so say which agent it came from.
        try:
            event = json.loads(data)
            if isinstance(event, dict):
                event["vehla_agent"] = "codex"
                data = json.dumps(event).encode()
        except Exception:
            pass
    if AGENT == "antigravity":
        # Its payload doesn't name the event, so the hooks file passes it in.
        try:
            event = json.loads(data)
            if isinstance(event, dict):
                event["vehla_agent"] = "antigravity"
                event["hook_event_name"] = ANTIGRAVITY_EVENT
                data = json.dumps(event).encode()
        except Exception:
            pass
    out = b""
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(1.5)
        s.connect(SOCK)
        s.sendall(data)
        s.shutdown(socket.SHUT_WR)
        s.settimeout(WAIT)
        while True:
            chunk = s.recv(65536)
            if not chunk:
                break
            out += chunk
    except Exception:
        pass
    if CURSOR and not out.strip():
        out = fallback(data)
    if AGENT == "antigravity" and not out.strip():
        out = antigravity_fallback()
    sys.stdout.buffer.write(out)
    sys.exit(0)
    """# + "\n"

    @discardableResult
    public static func installScript() throws -> String {
        try FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
        return scriptPath
    }

    public static var scriptInstalled: Bool {
        (try? String(contentsOfFile: scriptPath, encoding: .utf8)) == script
    }

    /// A `hooks` block to merge into `~/.claude/settings.json`. Nothing is written for you.
    public static func settingsSnippet() -> String {
        let command = "/usr/bin/python3 \(scriptPath)"
        func entry(_ extra: [String: Any] = [:]) -> [[String: Any]] {
            var hook: [String: Any] = ["type": "command", "command": command]
            for (k, v) in extra { hook[k] = v }
            return [["hooks": [hook]]]
        }
        let hooks: [String: Any] = [
            "PermissionRequest": entry(["timeout": 120]),
            "SessionStart": entry(["async": true]),
            "UserPromptSubmit": entry(["async": true]),
            "PreToolUse": entry(["async": true]),
            "Stop": entry(["async": true]),
            "SessionEnd": entry(["async": true]),
        ]
        let data = try? JSONSerialization.data(
            withJSONObject: ["hooks": hooks], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    public static var cursorHooksPath: String { NSHomeDirectory() + "/.cursor/hooks.json" }

    /// The contents for `~/.cursor/hooks.json`. Cursor's shell hook runs before every command (not only the
    /// ones Cursor would ask about), so every command the agent runs comes to the Notch.
    public static func cursorSnippet() -> String {
        let command = "/usr/bin/python3 \(scriptPath) cursor"
        func entry(_ timeout: Int? = nil) -> [[String: Any]] {
            var hook: [String: Any] = ["command": command]
            if let timeout { hook["timeout"] = timeout }
            return [hook]
        }
        let hooks: [String: Any] = [
            "beforeShellExecution": entry(120),
            "beforeMCPExecution": entry(120),
            "sessionStart": entry(5),
            "beforeSubmitPrompt": entry(5),
            "postToolUse": entry(5),
            "stop": entry(5),
            "sessionEnd": entry(5),
        ]
        let data = try? JSONSerialization.data(
            withJSONObject: ["version": 1, "hooks": hooks], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    public static var codexHooksPath: String { NSHomeDirectory() + "/.codex/hooks.json" }

    /// The contents for `~/.codex/hooks.json`: the same layout as Claude Code's hooks. Codex asks you to trust
    /// new hooks once (`/hooks` in the CLI, Settings > Hooks in the app) before it runs them.
    public static func codexSnippet() -> String {
        let command = "/usr/bin/python3 \(scriptPath) codex"
        func entry(_ extra: [String: Any]) -> [[String: Any]] {
            var hook: [String: Any] = ["type": "command", "command": command]
            for (k, v) in extra { hook[k] = v }
            return [["hooks": [hook]]]
        }
        let hooks: [String: Any] = [
            "PermissionRequest": entry(["timeout": 120, "statusMessage": "Waiting for approval in the Notch"]),
            "SessionStart": entry(["async": true]),
            "UserPromptSubmit": entry(["async": true]),
            "PreToolUse": entry(["async": true]),
            "Stop": entry(["async": true]),
            "SessionEnd": entry(["async": true, "timeout": 1]),
        ]
        let data = try? JSONSerialization.data(
            withJSONObject: ["hooks": hooks], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    public static var antigravityHooksPath: String { NSHomeDirectory() + "/.gemini/config/hooks.json" }

    /// The name our hooks are grouped under in Antigravity's `hooks.json`.
    public static let antigravityHookName = "vehla-notch"

    /// The contents for `~/.gemini/config/hooks.json`, which the Antigravity app, IDE and CLI all read. Only
    /// shell commands wait for approval; its hook runs before every one of them.
    public static func antigravitySnippet() -> String {
        func handler(_ event: String, timeout: Int) -> [String: Any] {
            ["type": "command", "command": "/usr/bin/python3 \(scriptPath) antigravity \(event)", "timeout": timeout]
        }
        let hooks: [String: Any] = [
            "SessionStart": [handler("SessionStart", timeout: 5)],
            "PreInvocation": [handler("PreInvocation", timeout: 5)],
            "PreToolUse": [["matcher": "run_command", "hooks": [handler("PreToolUse", timeout: 120)]]],
            "PostToolUse": [["matcher": "*", "hooks": [handler("PostToolUse", timeout: 5)]]],
            "Stop": [handler("Stop", timeout: 5)],
        ]
        let data = try? JSONSerialization.data(
            withJSONObject: [antigravityHookName: hooks], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// An older copy of the script is replaced, so a new version reaches agents without another Install.
    public static func updateScriptIfInstalled() {
        guard FileManager.default.fileExists(atPath: scriptPath), !scriptInstalled else { return }
        _ = try? installScript()
    }
}

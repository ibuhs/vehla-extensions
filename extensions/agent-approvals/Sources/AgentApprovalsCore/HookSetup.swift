import Foundation

/// One-click setup: adds this extension's hooks to an agent's own settings file, and takes them out again,
/// leaving everything else in the file alone. A copy of the file is kept next to it before the first change.
public enum HookSetup {
    public enum Agent: String, CaseIterable, Sendable {
        case claude, cursor, codex, antigravity

        public var name: String {
            switch self {
            case .claude: return "Claude Code"
            case .cursor: return "Cursor"
            case .codex: return "Codex"
            case .antigravity: return "Antigravity"
            }
        }

        public var settingsPath: String {
            switch self {
            case .claude: return NSHomeDirectory() + "/.claude/settings.json"
            case .cursor: return HookInstaller.cursorHooksPath
            case .codex: return HookInstaller.codexHooksPath
            case .antigravity: return HookInstaller.antigravityHooksPath
            }
        }

        /// Whether the agent looks installed, so there is no point offering a setup for an app that isn't there.
        public var isPresent: Bool {
            let fm = FileManager.default
            switch self {
            case .claude: return fm.fileExists(atPath: NSHomeDirectory() + "/.claude")
            case .cursor: return fm.fileExists(atPath: NSHomeDirectory() + "/.cursor")
                || fm.fileExists(atPath: "/Applications/Cursor.app")
            case .codex: return fm.fileExists(atPath: NSHomeDirectory() + "/.codex")
            // Not just `~/.gemini`, which other Google tools create too.
            case .antigravity:
                return ["antigravity", "antigravity-ide", "antigravity-cli"]
                    .contains { fm.fileExists(atPath: NSHomeDirectory() + "/.gemini/" + $0) }
            }
        }
    }

    public enum SetupError: LocalizedError, Equatable {
        case unreadable(String)
        public var errorDescription: String? {
            if case .unreadable(let path) = self {
                return "\((path as NSString).abbreviatingWithTildeInPath) isn't plain JSON, so it was left alone."
            }
            return nil
        }
    }

    /// Every command this extension adds runs its own script, which is how its entries are recognised.
    static let marker = "/.vehla/agent-approvals/hook.py"

    // MARK: Files

    public static func isConnected(_ agent: Agent) -> Bool {
        let data = FileManager.default.contents(atPath: agent.settingsPath)
        return (try? isConnected(agent, in: data)) ?? false
    }

    /// Installs the script and adds the hooks. Returns the backup made, if the file existed.
    @discardableResult
    public static func connect(_ agent: Agent) throws -> String? {
        try HookInstaller.installScript()
        return try rewrite(agent.settingsPath) { try merge(agent, into: $0) }
    }

    @discardableResult
    public static func disconnect(_ agent: Agent) throws -> String? {
        try rewrite(agent.settingsPath) { try remove(agent, from: $0) }
    }

    static func rewrite(_ path: String, _ change: (Data?) throws -> Data) throws -> String? {
        let fm = FileManager.default
        let existing = fm.contents(atPath: path)
        let updated = try change(existing)
        if updated == existing { return nil }
        var backup: String?
        if let existing, !existing.isEmpty {
            let copy = path + ".before-vehla"
            // Only the first: later changes must not replace the copy of the file as it was before us.
            if !fm.fileExists(atPath: copy) { try existing.write(to: URL(fileURLWithPath: copy)) }
            backup = copy
        }
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let mode = (try? fm.attributesOfItem(atPath: path)[.posixPermissions]) as? Int
        try updated.write(to: URL(fileURLWithPath: path), options: .atomic)
        if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path) }
        return backup
    }

    // MARK: Merging (pure, so it can be tested)

    public static func isConnected(_ agent: Agent, in data: Data?) throws -> Bool {
        if agent == .antigravity {
            guard let ours = try root(data, path: agent.settingsPath)[HookInstaller.antigravityHookName] as? [String: Any],
                  ours["enabled"] as? Bool != false else { return false }
            return ["PreToolUse", "PostToolUse", "PreInvocation", "Stop"].allSatisfy { event in
                (ours[event] as? [Any] ?? []).contains { isOurs($0) }
            }
        }
        let hooks = try root(data, path: agent.settingsPath)["hooks"] as? [String: Any] ?? [:]
        return events(agent).allSatisfy { event in
            (hooks[event] as? [Any] ?? []).contains { isOurs($0) }
        }
    }

    /// Adds the hooks, replacing any earlier copy of ours, so running it twice changes nothing.
    public static func merge(_ agent: Agent, into data: Data?) throws -> Data {
        var object = try root(data, path: agent.settingsPath)
        if agent == .antigravity {
            // Its file groups hooks by name, so ours is one entry beside anyone else's.
            let ours = try root(Data(HookInstaller.antigravitySnippet().utf8), path: agent.settingsPath)
            object[HookInstaller.antigravityHookName] = ours[HookInstaller.antigravityHookName]
            return try encode(object)
        }
        var hooks = object["hooks"] as? [String: Any] ?? [:]
        let ours = wanted(agent)
        for (event, entries) in ours {
            let kept = (hooks[event] as? [Any] ?? []).filter { !isOurs($0) }
            hooks[event] = kept + entries
        }
        object["hooks"] = hooks
        if agent == .cursor, object["version"] == nil { object["version"] = 1 }
        return try encode(object)
    }

    public static func remove(_ agent: Agent, from data: Data?) throws -> Data {
        guard let data, !data.isEmpty else { return data ?? Data() }
        var object = try root(data, path: agent.settingsPath)
        if agent == .antigravity {
            guard object[HookInstaller.antigravityHookName] != nil else { return data }
            object[HookInstaller.antigravityHookName] = nil
            return try encode(object)
        }
        guard var hooks = object["hooks"] as? [String: Any] else { return data }
        for (event, value) in hooks {
            guard let entries = value as? [Any] else { continue }
            let kept = entries.filter { !isOurs($0) }
            if kept.count == entries.count { continue }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        if hooks.isEmpty { object["hooks"] = nil } else { object["hooks"] = hooks }
        return try encode(object)
    }

    static func events(_ agent: Agent) -> [String] { Array(wanted(agent).keys) }

    private static func wanted(_ agent: Agent) -> [String: [Any]] {
        let snippet: String
        switch agent {
        case .claude: snippet = HookInstaller.settingsSnippet()
        case .cursor: snippet = HookInstaller.cursorSnippet()
        case .codex: snippet = HookInstaller.codexSnippet()
        case .antigravity: snippet = HookInstaller.antigravitySnippet()
        }
        let object = (try? JSONSerialization.jsonObject(with: Data(snippet.utf8))) as? [String: Any]
        return object?["hooks"] as? [String: [Any]] ?? [:]
    }

    /// Claude Code nests commands in matcher groups (`{"hooks": [{"command": ...}]}`); Cursor lists them directly.
    private static func isOurs(_ entry: Any) -> Bool {
        guard let dict = entry as? [String: Any] else { return false }
        if let command = dict["command"] as? String, command.contains(marker) { return true }
        if let inner = dict["hooks"] as? [Any], !inner.isEmpty { return inner.allSatisfy(isOurs) }
        return false
    }

    private static func root(_ data: Data?, path: String) throws -> [String: Any] {
        guard let data, !data.trimmingCharacters().isEmpty else { return [:] }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw SetupError.unreadable(path)
        }
        return object
    }

    private static func encode(_ object: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        return data
    }
}

private extension Data {
    func trimmingCharacters() -> Data { filter { ![0x20, 0x0A, 0x0D, 0x09].contains($0) } }
}

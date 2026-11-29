# Agent Approvals (Notch)

Monitor Claude Code, Codex, Cursor and Antigravity agents and approve their permission requests from the Notch.

- **Closed Notch:** while an agent works it shows the project and what it's doing (e.g. "api · Editing
  Limiter.swift") with a timer for the current task, and "+N more" when several run. A pending request takes
  its place with **Approve** / **Deny** buttons; a finished agent shows a short "finished" activity.
- **Tab:** pending requests (with a risk rating), live sessions, and recent decisions.
  High-risk commands (`rm -rf`, `sudo`, force-push, `curl | sh`, edits to `~/.ssh`, ...) can never be
  "always allowed".

## How it works
Claude Code hooks run `~/.vehla/agent-approvals/hook.py`, which relays the hook payload over a private
Unix socket (`0600`, in a `0700` folder) to this extension and prints the answer. If the Notch is off,
the extension isn't running, or you don't answer within ~95s, the script prints nothing and Claude
Code falls back to its normal prompt. Nothing is ever approved by default.

## Codex
Codex's hooks have the same layout and reply as Claude Code's; the script runs as `hook.py codex` and marks
the events so they show as **Codex**. File edits (`apply_patch`) are shown as edits to the files they touch,
not as shell commands. Codex asks you to trust new hooks once before it runs them: `/hooks` in the CLI, or
Settings > Hooks in the app. If the Notch is off or you don't answer, Codex asks as usual.

## Antigravity
Set up adds one entry named `vehla-notch` to `~/.gemini/config/hooks.json`, which the Antigravity app, IDE and
CLI read. The script runs as `hook.py antigravity <event>` because its payload doesn't name the event.

- Its hook runs before **every** shell command, so each one waits in the Notch. Approve sends `auto_approve`
  (your own deny rules still apply).
- If the Notch is off or you don't answer, the script answers `ask`, so Antigravity prompts you. That includes
  commands it would otherwise have run by itself.
- File reads, edits and searches show as activity but aren't gated.
- Built from the documentation; the behaviour hasn't been tried against a live Antigravity.

## Cursor
Cursor's hooks run the same script as `hook.py cursor`. Its events are translated into the same sessions
and requests (marked **Cursor**), and answers go back as Cursor's `permission: allow / deny`.

- Cursor's shell hook runs before **every** command, not only the ones Cursor would ask about, so every
  shell command and MCP tool call the agent makes waits for you in the Notch. "Always allow" helps for
  repeated safe commands.
- If the Notch is off or you don't answer, the script answers `ask`, so Cursor shows its own prompt.
  (Cursor may block a permission hook that prints nothing, so the script always prints a valid reply.)
- File reads and edits are shown as activity but not gated.

## Setup
Open the tab's gear and press **Set up** next to Claude Code, Codex, Cursor or Antigravity. It installs the relay script and adds
only this extension's hooks to the agent's own settings (`~/.claude/settings.json`, `~/.codex/hooks.json` or
`~/.cursor/hooks.json`),
keeping everything else in the file. Before its first change it saves the file as `<name>.before-vehla`.
**Remove** takes out only these hooks. A file that isn't plain JSON (for example one with comments) is left
alone with a message. The copy button next to each agent gives the hooks to add by hand instead.

The extension loads at Notch start (`background: true`) so it can listen while the Notch is closed.

## Develop
`swift test` runs the protocol, risk and session tests plus a real hook-script round trip.
`./build.sh` builds `dist/Agent Approvals`.

# Tether

A small always-on-top macOS overlay that keeps your Claude sessions and to-dos in view, so nothing you started gets forgotten.

- Every Claude Code session you prompt becomes a task on its own.
- Each task shows what Claude is doing: **working**, **needs you**, or **finished**.
- When Claude keeps a step list, the task shows it as a progress bar.
- Click a task to jump to its session: the Claude app switches to that session and comes to the front. A terminal session brings the terminal app forward.
- Tick a task to finish it and remove it from view. "Undo" stays for a few seconds.
- Unlink a session to stop following it, or add plain to-dos of your own.
- Pin one task as **Now**. Collapse the board to a pill when you want it out of the way.

## Build and run

```bash
./scripts/build-app.sh
```

```bash
open dist/Tether.app
```

Tether has no Dock icon. It lives in the overlay and in the menu bar (checklist icon), where you can hide it, turn automatic adding off, or quit.

## Connecting Claude Code

Click **Connect** in the overlay, or "Connect to Claude Code…" in the menu bar. Tether adds one hook command to `~/.claude/settings.json` for these events: `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Notification`, `Stop`, `SessionEnd`. Your settings are backed up to `~/.tether/backups` first, and "Disconnect" removes the hook again.

The hook is `~/.tether/hook.sh`. It copies each event into `~/.tether/events` and prints nothing. The app reads the events from there. Nothing leaves your Mac.

## How a task changes state

| Claude Code event | Task becomes |
| --- | --- |
| You send a prompt | Working (the task is created on the first prompt) |
| Claude asks permission, asks a question, or has a plan to approve | Needs you |
| The tool runs, or Claude moves on | Working |
| Claude ends its turn | Finished |
| You interrupt, or the session closes mid-work | Paused |

Claude Code sends no event when you interrupt, so Tether reads the end of the session transcript to notice it.

## Layout

- `Sources/TetherCore`: the task model, event handling (`Reducer.swift`), and the hook installer. No UI.
- `Sources/Tether`: the overlay window, views, and menu bar.
- `Tests/TetherCoreTests`: run with `swift test`.

Your tasks are saved in `~/.tether/tasks.json`.

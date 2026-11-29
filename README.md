# Tether

A small always-on-top macOS overlay that keeps your Claude sessions and to-dos in view, so nothing you started gets forgotten.

<img src="docs/preview.png" width="308" alt="Tether showing four tasks: one working with a progress bar, one waiting on you, one finished, and one plain to-do">

- Every Claude Code session you prompt becomes a task on its own.
- Each task shows what Claude is doing: **working**, **needs you**, or **finished**.
- When Claude keeps a step list, the task shows it as a progress bar.
- Click a task to jump to its session: the Claude app switches to that session and comes to the front. A terminal session brings the terminal app forward.
- Tick a task to finish it and remove it from view. "Undo" stays for a few seconds.
- Unlink a session to stop following it, or add plain to-dos of your own.
- Pin one task as **Now**. Collapse the board to a pill when you want it out of the way.
- The overlay stays fixed on screen while you switch desktops.

Tether is a personal project. It is not affiliated with or endorsed by Anthropic. "Claude" and "Claude Code" are Anthropic's names.

## Requirements

- macOS 14 or later (developed and tested on macOS 26)
- Xcode 16 or later, to build
- Claude Code, in the terminal or in the Claude desktop app

## Build and run

```bash
./scripts/build-app.sh
```

```bash
open dist/Tether.app
```

Tether has no Dock icon. It lives in the overlay and in the menu bar (checklist icon), where you can hide it, turn automatic adding off, or quit.

## Connecting Claude Code

Click **Connect** in the overlay, or "Connect to Claude Code…" in the menu bar. Tether adds one hook command to `~/.claude/settings.json` for these events: `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Notification`, `Stop`, `SessionEnd`.

- Your settings are backed up to `~/.tether/backups` first. If the backup fails, nothing is changed. The five most recent backups are kept.
- The file is rewritten as sorted, pretty-printed JSON, so its key order and spacing change. Its contents do not.
- A symlinked `settings.json` stays a symlink; the file it points to is updated.

## Uninstalling

Disconnect before you delete anything: choose "Disconnect from Claude Code" in the menu bar. That removes Tether's command from your settings and leaves your other hooks alone. If you delete `~/.tether` while still connected, every Claude Code event will try to run a script that no longer exists.

Then quit Tether and delete the app and `~/.tether`.

## What Tether stores, and where

Everything stays on your Mac. Tether has no network code.

- **`~/.tether/events`**: the hook (`~/.tether/hook.sh`) copies each Claude Code event here, and the app deletes each file as it reads it. Events are whatever Claude Code hands to hooks, which includes your full prompts, tool inputs, and tool output such as file contents and command results. If Tether is not running, events wait here until it is (up to 3,000 files, after which new ones are dropped).
- **`~/.tether/tasks.json`**: your tasks. For a linked session this holds the title, the session's folder, the path of its transcript, Claude's step list, and the question Claude is waiting on.
- **`~/.tether/backups`**: copies of your Claude settings from before each change. These contain whatever your settings contain, including any keys in their `env` block.

The folder and everything in it are readable only by your macOS account.

## Things it does that you should know about

Tether leans on parts of macOS and the Claude app that are not public interfaces. Each can stop working after an update.

- **Staying fixed across desktops** uses private window-server functions (SkyLight) to move the overlay out of the desktops and into its own layer. It is on by default. Turn it off with "Stay put when switching desktops" in the menu bar, or, if the overlay will not appear at all:

  ```bash
  defaults write io.github.drenibra.tether pinToScreen -bool false
  ```

- **Opening a session in the Claude app** sends it a `claude://claude.ai/epitaxy/<session>` link, the same link the app uses for its own sessions. The session id comes from the `CLAUDE_CODE_HOST_SESSION_ID` variable the app sets for hooks. Neither is documented.
- **Finding a session it has no id for**: Tether reads the Claude app's session list (`claude-code-sessions/local_*.json` inside each `~/Library/Application Support/Claude*` folder) to match the session, and reads the command line of running Claude app instances to tell profiles apart. It only reads these.
- **Noticing an interrupt**: Claude Code sends no event when you interrupt, so Tether reads the last few kilobytes of the session transcript to see it.

## How a task changes state

| Claude Code event | Task becomes |
| --- | --- |
| You send a prompt | Working (the task is created on the first prompt) |
| Claude asks permission, asks a question, or has a plan to approve | Needs you |
| The tool runs, or Claude moves on | Working |
| Claude ends its turn | Finished |
| You interrupt, or the session closes mid-work | Paused |

## Layout

- `Sources/TetherCore`: the task model, event handling (`Reducer.swift`), and the hook installer. No UI.
- `Sources/Tether`: the overlay window, views, menu bar, session opening, and the desktop pin.
- `Tests/TetherCoreTests`: run with `swift test`.

## License

MIT. See [LICENSE](LICENSE).

# Perch

A tiny floating pill for macOS that shows what Claude Code is doing while you're in another app (Chrome, Figma, wherever). It sits anywhere on screen or perches on the edge of your display, and tells you when Claude is working, finished, or waiting on you.

<p>
  <img src="docs/working.png" height="80" alt="Working pill">
  <img src="docs/needs-input.png" height="80" alt="Needs input pill">
  <img src="docs/done.png" height="80" alt="Done pill">
  <img src="docs/dock-right-multi.png" height="98" alt="Tab docked to the right edge">
</p>
<img src="docs/expanded.png" width="392" alt="Expanded list of sessions">

| State | Looks like |
|---|---|
| **Working** | coral spinning asterisk + elapsed time |
| **Needs input** | pulsing amber dot and amber outline. Covers permission prompts, `AskUserQuestion`, and plan approval |
| **Done** | green check + how long the turn took |
| **Interrupted / Idle** | grey |

- **Shows up when you leave the terminal.** It hides while the app running Claude (Terminal, iTerm2, Ghostty, VS Code, …) is in front.
- **Fits its content.** The pill is only as wide as what it's showing.
- **Drag it anywhere.** The position is saved.
- **Dock it to a side.** Push it against the left or right edge of a screen and it turns into a small tab sticking out from that edge. Hover over the tab to open the list from the side. Pull it about 40pt away from the edge to make it a floating pill again. It won't dock on an edge that leads to another display.
- **Hover** to expand it into a list of every session, with what each one is doing: current tool, the question it's asking, or the last line of its reply.
- **Click** a session to jump to it. In Terminal and iTerm2 it opens the exact tab. Other apps are just brought to the front.
- **Sounds** (off by default): *Ping* when Claude needs you, *Glass* when it's done.
- **Menu bar ✳** (or right-click the pill): show/hide, sounds, hide-in-terminal, reset position, quit.

## Install

Requires macOS 14+ and the Xcode Command Line Tools (`xcode-select --install`). No other dependencies.

```bash
git clone https://github.com/lakshay007/perch.git
cd perch
./install.sh
```

This builds the app, copies it to `~/Applications/Perch.app`, adds hooks to `~/.claude/settings.json`, and launches it. Your original settings are backed up once to `~/.claude/settings.json.perch-backup`.

Claude Code reads hooks when a session starts, so **restart open Claude Code sessions** (or run `/hooks` in them) to connect them. After that, the hooks also start the widget if it isn't running.

The first time you click a session in Terminal or iTerm2, macOS asks whether Perch may control that app. That permission is what lets it open the exact tab.

## Uninstall

```bash
./uninstall.sh
```

This removes the hooks from `~/.claude/settings.json` (everything else in that file is left alone), the app, and its saved state.

## How it works

- Each Claude Code hook event (`UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `Notification`, `Stop`, …) runs `Perch hook`, which writes a small JSON state file per session to `~/Library/Application Support/Perch/sessions/`. It takes about 7 ms and never blocks Claude.
- The app watches that folder and renders the most urgent session: needs input first, then a finished session you haven't looked at, then working.
- No hook fires when you press **Esc**, so for quiet sessions the app checks the end of the transcript for Claude Code's interrupt marker.
- A session disappears when its `claude` process exits.

It's a single native AppKit + SwiftUI app. The same binary is both the widget and the hook command. `build.sh` compiles it with `swiftc`, so no Xcode project is needed.

---

Not affiliated with Anthropic. Claude and Claude Code are trademarks of Anthropic.

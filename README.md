# NotchPilot

A small control panel that lives in your MacBook's notch. Watch what Claude Code is doing, send it prompts and answer its permission requests without switching back to the terminal. It also keeps an eye on your local dev servers and connected test devices.

The interface is in Turkish.

## Features

- **Notch at a glance:** the notch stays a fixed size. The left side shows how many Claude sessions and subagents are working (or a yellow "İzin" when a permission is waiting), the right side shows how many localhost servers are running. Hover to open the full panel.
- **Sessions:** every open Claude Code session with its last request, the tool running right now, elapsed time and subagents. Card order never jumps around.
- **Prompt:** type to any session from the notch. Enter sends, Option+Enter adds a line. If Claude is busy, the message is queued.
- **Permissions:** when Claude asks for permission, a card opens by itself: Deny, Allow for this session, or Allow. Multiple-choice questions are answered here too. The same question stays open in the terminal; whichever answer comes first wins.
- **Devices:** connected Android phones and emulators (when adb is already running) and booted iOS simulators.
- **Localhost:** local servers with CPU and memory use, plus Open and Stop. Appium, ChromeDriver and WebDriverAgent show up by name; adb, emulator, OrbStack and other background services are hidden.
- **Sounds:** a short sound when a permission is requested and when Claude finishes. Mute from the speaker button at the bottom of the panel.

Works on every desktop and in full screen.

## Requirements

- Apple silicon Mac, macOS 14 or later
- Xcode Command Line Tools (`xcode-select --install`)
- Claude Code with mod support (tested on 2.1.348)
- Xcode, only for the iOS simulator list

## Install

```bash
git clone https://github.com/<your-username>/notchpilot.git
cd notchpilot
bash mod_kur.sh       # installs the Claude Code mod (backs up settings.json first)
bash build.sh         # builds and installs to ~/Applications, then opens it
```

Add `--giris` to `build.sh` to start NotchPilot at login. Restart any open Claude Code sessions afterwards.

## Uninstall

```bash
pkill -x NotchPilot
rm -rf ~/Applications/NotchPilot.app ~/.claude/mods/notchpilot ~/.claude/notchpilot
rm -f ~/Library/LaunchAgents/com.berkaybarlas.notchpilot.plist
```

Then remove `~/.claude/mods/notchpilot` from `CLAUDE_CODE_PLUGIN_DIRS` in `~/.claude/settings.json`.

## How it works

| Part | Role |
|---|---|
| `Sources/main.swift` | Notch window, sessions, devices and localhost list |
| `Sources/Istekler.swift` | Permission cards, questions, prompt field |
| `Sources/Kopru.swift` | Unix socket that talks to Claude sessions |
| `mod/notchpilot/` | Claude Code mod: writes session state, relays prompts and answers |

The mod writes session state to `~/.claude/notchpilot/oturumlar/`. Prompts and permission answers go through the `~/.claude/notchpilot/notchpilot.sock` socket. The app never connects to the internet; it only probes ports on this machine.

## Security

- Approvals are never read from files, because any process can write a file. Before asking for a permission or waiting for a prompt, the mod checks that the socket is held by exactly `~/Applications/NotchPilot.app`. A copy with the same name in another folder is rejected.
- The socket is readable only by your user (0600) and only accepts connections from your user.
- "Allow for this session" is never written to settings; it ends when the session closes.
- Requests longer than 20,000 characters can't be approved from the notch; review them in the terminal.
- Permission buttons are locked for 0.7 seconds after a card appears, to prevent accidental clicks.

These measures don't fully protect against malicious software already running as your user.

## Testing

```bash
claude plugin test mod/notchpilot
NOTCHPILOT_RESIM=/tmp/n.png ~/Applications/NotchPilot.app/Contents/MacOS/NotchPilot   # renders the views to images
```

The `_acik.png` image shows real requests from your open sessions; check it before sharing.

## License

MIT. Not an official Anthropic product.

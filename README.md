# Agent desktop

A second Windows desktop for AI agents. An agent can open programs, click, type and take screenshots there, even while the PC is locked, without touching your mouse or screen.

It is a [Claude Code](https://claude.com/claude-code) skill, but the agent only runs one PowerShell script, so any agent that can run commands can use it.

It uses a Windows **child session**: a second desktop under your own account, with your own files and programs. There is no virtual machine, and no Remote Desktop port is opened. The lock screen is not bypassed; your main desktop stays locked and still needs your password.

> [!WARNING]
> An agent using this acts as you. It can open your files and your signed-in programs. Only use it with an agent you would trust at your own keyboard. This is a personal project, tested on one PC, and it comes without any warranty.

## Requirements

- Windows 11 Pro (tested on 25H2). Windows Home does not have child sessions.
- Windows PowerShell 5.1, which is part of Windows.
- An administrator prompt once, for the setup.
- A PC that stays awake: plugged in, lid open, no automatic sleep.

## Install

1. Put this repository in your Claude Code skills folder:

   ```powershell
   git clone https://github.com/aljaz77/agent-desktop "$HOME\.claude\skills\agent-desktop"
   ```

   If you set `CLAUDE_CONFIG_DIR`, use its `skills` folder instead.

2. Turn on child sessions. Windows asks for administrator approval:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\.claude\skills\agent-desktop\setup.ps1"
   ```

3. Start a new Claude Code session and ask, for example: *"Use the agent desktop to open Calculator."*

A window named "Agent desktop" opens and asks for your Windows password. After you sign in it hides behind a tray icon. You sign in again after each restart, sign-out or force close, and this cannot be done while the PC is locked. The scripts never see or store your password.

## Use

Right-click the tray icon to:

- **View screen / Hide screen**: watch what the agent does, or take over.
- **Send to agent desktop / Bring to this desktop**: move a window.
- **Force close**: sign out the agent desktop. Unsaved work in it is lost.

**Ctrl+Alt+Page Down** sends the window in front to the agent desktop. If you are looking at the agent's screen, it brings the agent's front window to you.

Agents use `desktop.ps1`:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File desktop.ps1 start
powershell -NoProfile -ExecutionPolicy Bypass -File desktop.ps1 open notepad.exe
powershell -NoProfile -ExecutionPolicy Bypass -File desktop.ps1 screenshot screen.png
powershell -NoProfile -ExecutionPolicy Bypass -File desktop.ps1 click 400 300
```

All commands, and the rules the agent is given, are in [SKILL.md](SKILL.md).

### Moving windows

Windows cannot move a running program to another desktop. "Send" therefore closes the window normally and opens the same file or folder on the other side. Undo history, half-filled forms and anything running inside the program are lost. If the program asks about unsaved work, nothing is forced.

| Works with | Refused |
|---|---|
| File Explorer, Word, Excel, VS Code with a folder open, Notepad, Notepad++, Paint | Browsers and terminals |
| Programs that show a full file path in their title, or were started with one file | Programs running as administrator |
| PowerPoint (written, not tested) | Any window whose open file is not certain |

VS Code and Store apps such as Notepad and Paint can only be moved when they have a single window open.

## How it works

| File | Runs on | Does |
|---|---|---|
| `desktop.ps1` | main desktop | The command the agent runs |
| `tray.ps1`, `Tray.cs` | main desktop | Tray icon, and the window that shows the child session |
| `helper.ps1` | agent desktop | Mouse, keyboard, screenshots |
| `move.ps1` | both | Finds, closes and reopens windows |
| `common.ps1` | both | Session functions, log |
| `setup.ps1` | once | Turns child sessions on or off |

`desktop.ps1` talks to the helper through a named pipe. The tray and helper are started in the right session through a temporary scheduled task without triggers, which is deleted right after.

## Security

- **No network access:** it opens no ports. The pipe refuses connections from other computers.
- **Your account only:** the pipe accepts only your own Windows account, and refuses low-integrity processes such as a sandboxed browser tab. The client also checks who owns the pipe before sending anything.
- **Nothing is elevated**, except `setup.ps1`.
- **Nothing is shared by the connection:** clipboard, drives, printers, smart cards and microphone are turned off.
- **The log** has commands and program names, never typed text. It is in `%USERPROFILE%\.agent-desktop`, together with the default screenshot, which can show private things.

**What it does not protect against:** a program already running under your account can use the pipe too, as it can already do most things you can. The agent can also be misled by text it reads on screen. `SKILL.md` tells it not to follow such text, but that is an instruction, not a technical barrier.

## Limits

- Programs running as administrator, and administrator prompts, cannot be controlled.
- Some programs allow only one copy per account and will not start on both desktops.
- Two agents should not use it at the same time; they share one mouse and keyboard.
- Word and Notepad may reopen your earlier documents on the agent desktop.

### Not tested yet

`setup.ps1` as a script (the settings it changes were tested), PowerPoint, battery power, a closed lid, games, and pressing the hotkey on a real keyboard.

## Uninstall

1. Right-click the tray icon and choose **Force close**.
2. Turn child sessions off again:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\.claude\skills\agent-desktop\setup.ps1" -Undo
   ```

3. Delete the skill folder and `%USERPROFILE%\.agent-desktop`.

`setup.ps1` changes two things: the Windows child session setting, and the value `RemoteDesktop_SuppressWhenMinimized` under `HKCU\Software\Microsoft\Terminal Server Client`. `-Undo` turns the first off and removes the second, whatever they were before.

## Credits

The Remote Desktop hosting in `Tray.cs` is adapted from [child-desktop-kit](https://github.com/CiprianCodes/child-desktop-kit) by CiprianCodes, under the MIT License. See [LICENSE-child-desktop-kit.txt](LICENSE-child-desktop-kit.txt).

## License

[MIT](LICENSE)

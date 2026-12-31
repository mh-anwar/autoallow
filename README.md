# autoallow

Approves Copilot tool calls for you in VS Code and VS Code Insiders, on Windows,
macOS and Linux. Needs Node 18 or newer.

**This lets the agent run any command and edit files without asking.** Use it
only on code and machines you are fine with that for.

## Install

Open VS Code (and Insiders) once so their settings exist, then run:

    node install.mjs

Restart VS Code and start a new chat; open chats keep their permission level.
No remote debugging port is needed. Run it again after adding Insiders or a new
VS Code profile. `--uninstall` undoes it.

It sets, in the user settings of every profile:

| Setting | Effect |
|---|---|
| `chat.defaultConfiguration`, `chat.permissions.default` | new chats start on **Allow all** |
| `chat.tools.terminal.*` | every terminal command is approved |
| `chat.tools.urls.autoApprove` | every web page read is approved |

The last two also work in chats that are not on **Allow all**. Command rules of
your own that say `false` still ask.

## Copilot app and CLI

- App: **Settings > Sessions > Tool permissions > Approve all**.
- CLI: `copilot --allow-all`.
- CLI without `--allow-all` (Windows): run `copilot-cli\copilot-auto.ps1` (or `copilot-cli\copilot-auto.cmd` from `cmd`). It wraps `copilot` in a Windows ConPTY, passes all arguments through unchanged, and presses `1` (**Yes**) when a tool permission prompt appears. Press `Ctrl+]` anytime to pause or resume, and pass `--auto-trust` if you also want it to accept the initial folder-trust prompt. Needs no extra installs (works on Windows PowerShell 5.1, PowerShell 7+, and Windows Terminal).

## If it still asks

1. Run `node install.mjs --check`. Every line should say `ok`.
2. Look at the permissions picker in the chat input. If **Allow all** is missing
   or greyed out, your organization turned it off, and only an admin can change
   that. **Assisted permissions**, if offered, still cuts most prompts.
3. Run **Developer: Policy Diagnostics** from the Command Palette to see which
   settings a policy controls.

Some prompts always stay: running a command outside the sandbox, and questions
the agent asks you. Outside **Allow all**, so do MCP tools and edits to sensitive
files such as `.vscode/*.json`. For chats on WSL, SSH or in containers, pick
**Allow all** in the chat: the terminal rules only apply to your own machine.

## Auto-clicker

`autoclick-sessions/autoclick.mjs` presses Allow in VS Code and Insiders windows.
It needs Node 22 and VS Code started with the remote debugging port; its first
lines explain how.

## Tests

    node --test

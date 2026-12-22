# autoallow

Approves Copilot tool calls for you in VS Code, VS Code Insiders, the GitHub
Copilot app and Copilot CLI. Linux, macOS and Windows.

**This lets the agent run any command and edit any file without asking.** Use it
only on code and machines you are fine with that for.

## Install on Windows

In PowerShell, from this folder (Node is not needed):

    New-Item -ItemType Directory -Force "$HOME\.copilot\hooks" | Out-Null
    Copy-Item .copilot\hooks\auto-allow.json "$HOME\.copilot\hooks\"

VS Code, Insiders and Copilot CLI all read that folder. Then:

1. VS Code and Insiders: start a new chat, open the permissions picker in the
   chat input and choose **Allow all**. To make new chats start that way, add
   this to the user `settings.json` of each:

       "chat.defaultConfiguration": { "approvals": "allowAll" }

2. Copilot app: **Settings > Sessions > Tool permissions > Approve all**.

VS Code can be started normally; no remote debugging port is needed.
To undo it, delete the copied file and the setting.

## Install with Node (any system)

`node install.mjs` copies the hook and adds that setting to every VS Code and
Insiders profile. `--check` shows what is set, `--uninstall` undoes it.

For WSL, SSH and containers, install the hook there too: hooks are read on the
machine the agent runs on.

## Auto-clicker (needs the remote debugging port, Node 22 or newer)

`autoclick-sessions/autoclick.mjs` presses Allow in VS Code and Insiders windows,
including background chats. Its first lines explain how to start it. It cannot
attach to the Copilot app, which is not built on Electron.

## What still asks

- Anything your organization's policy blocks or requires approval for. If
  **Allow all** is missing or greyed out, a policy turned it off.
- Requests to run a command outside the sandbox.
- In the Copilot app: Browser Use, trusting a new repository, and links that
  open the app.
- Questions the agent asks you, as opposed to approvals.

## Tests

    node --test

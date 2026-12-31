# Unblocking Copilot CLI on Windows (No Admin Required)

## 1. Fix `Failed to start MCP Servers: Shared writer storage I/O failed (operation=open_lock, os_error=5)`

`os_error=5` (`ERROR_ACCESS_DENIED`) happens when Copilot CLI's `runtime.node` cannot open its `.*-writer.lock` / `.*-writer.binding` files in `%USERPROFILE%\.copilot\`. Without admin access, this is caused by an orphaned `copilot` process still holding the lock, a file stuck in `DELETE_PENDING` / read-only state, or multiple terminals starting at the exact same instant and racing on the lock.

Run this in a normal (non-admin) PowerShell window:

```powershell
# 1. Close all Copilot / copilot-auto terminals, then stop any orphaned copilot processes
Get-Process -Name copilot -ErrorAction SilentlyContinue | Stop-Process -Force

# 2. Clear any read-only/hidden attributes and remove stale writer lock/binding files
$copilotDir = if ($env:COPILOT_HOME) { $env:COPILOT_HOME } else { Join-Path $HOME '.copilot' }
Get-ChildItem -LiteralPath $copilotDir -Force -Filter '.*-writer.*' -ErrorAction SilentlyContinue | ForEach-Object {
    attrib -r -h -s $_.FullName 2>$null
    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
}

# 3. Verify no lock files remain (should print nothing)
Get-ChildItem -LiteralPath $copilotDir -Force -Filter '.*-writer.*' -ErrorAction SilentlyContinue
```

If a file still refuses to delete, close VS Code too (its Copilot extension/terminal host can keep a `copilot` child process alive), re-run steps 1–3, then reopen your terminals staggered by **1–2 seconds** each.

## 2. Pull the latest `copilot-auto` fixes & Copilot CLI defaults

Run this in a normal PowerShell window, then restart your `copilot-auto` terminals:

```powershell
irm https://raw.githubusercontent.com/mh-anwar/autoallow/main/copilot-cli/install.ps1 | iex
```

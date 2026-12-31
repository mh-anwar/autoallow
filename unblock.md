# Unblocking Copilot CLI on Windows (No Admin Required)

## 1. Fix `Failed to start MCP Servers: Shared writer storage I/O failed (operation=open_lock, os_error=5)`

When `.mcp-writer.lock` / `.mcp-writer.binding` (in `%USERPROFILE%\.copilot\` or `%USERPROFILE%\.copilot\mcp-oauth-config\`) cannot be deleted without admin rights, **bypass the locked folder completely** by moving `COPILOT_HOME` to a fresh, user-owned directory (`%USERPROFILE%\.copilot-home`).

Run this in a normal (non-admin) PowerShell window, then open new terminals:

```powershell
$oldHome = Join-Path $HOME '.copilot'
$newHome = Join-Path $HOME '.copilot-home'

New-Item -ItemType Directory -Path $newHome -Force | Out-Null

# Copy readable config, settings, skills, agents, hooks, plugins, and sessions
# while skipping mcp-oauth-config and any locked *-writer.lock / *-writer.binding files.
$skipNames = @('mcp-oauth-config')
if (Test-Path -LiteralPath $oldHome -PathType Container) {
    Get-ChildItem -LiteralPath $oldHome -Force -ErrorAction SilentlyContinue | ForEach-Object {
        if ($skipNames -contains $_.Name) { return }
        if ($_.Name -like '*-writer.lock' -or $_.Name -like '*-writer.binding') { return }
        $dest = Join-Path $newHome $_.Name
        if (-not (Test-Path -LiteralPath $dest)) {
            Copy-Item -LiteralPath $_.FullName -Destination $dest -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    # Remove any copied lock files from nested subdirectories just in case
    Get-ChildItem -LiteralPath $newHome -Recurse -Force -Include '*-writer.lock','*-writer.binding' -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

# Persist COPILOT_HOME for your Windows user (no admin needed) and current shell
[Environment]::SetEnvironmentVariable('COPILOT_HOME', $newHome, 'User')
$env:COPILOT_HOME = $newHome

Write-Host "Switched COPILOT_HOME to $newHome -- restart your terminals now." -ForegroundColor Green
```

- Your GitHub Copilot login is stored in Windows Credential Manager (and `config.json` is copied over), so auth stays intact.
- Copilot CLI will create brand-new, user-owned MCP lock files inside `%USERPROFILE%\.copilot-home\`, so MCP servers start normally.
- If an OAuth-based MCP server asks to sign in again once, just re-auth it in the new clean store.
- **Emergency fallback (if you don't need built-in MCPs for a session):** run `copilot-auto --disable-builtin-mcps`.

## 2. Pull the latest `copilot-auto` fixes & Copilot CLI defaults

Run this in the same PowerShell window (it also auto-detects `os_error=5` locked files and applies the `COPILOT_HOME` migration automatically), then restart your `copilot-auto` terminals:

```powershell
irm https://raw.githubusercontent.com/mh-anwar/autoallow/main/copilot-cli/install.ps1 | iex
```

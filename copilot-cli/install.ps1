# Installs copilot-auto on Windows and adds it to your User PATH.
#
# One-liner (PowerShell):
#   irm https://raw.githubusercontent.com/mh-anwar/autoallow/main/copilot-cli/install.ps1 | iex

$ErrorActionPreference = 'Stop'

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    # PowerShell 7+ negotiates TLS automatically.
}

$baseUrl = 'https://raw.githubusercontent.com/mh-anwar/autoallow/main/copilot-cli'
$installDir = Join-Path $HOME '.copilot-auto'
$libDir = Join-Path $installDir 'lib'

New-Item -ItemType Directory -Path $libDir -Force | Out-Null

# Keep the .ps1 in lib\ so typing "copilot-auto" always resolves to copilot-auto.cmd,
# which launches PowerShell with -ExecutionPolicy Bypass (works even under Restricted policy).
$ps1Dest = Join-Path $libDir 'copilot-auto.ps1'
$localPs1 = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'copilot-auto.ps1' } else { '' }
if ($localPs1 -and (Test-Path -LiteralPath $localPs1 -PathType Leaf)) {
    Copy-Item -LiteralPath $localPs1 -Destination $ps1Dest -Force
} else {
    Invoke-WebRequest -UseBasicParsing -Uri ($baseUrl + '/copilot-auto.ps1') -OutFile $ps1Dest
}

# Remove any older top-level copilot-auto.ps1 so it cannot shadow copilot-auto.cmd.
$oldTopPs1 = Join-Path $installDir 'copilot-auto.ps1'
if (Test-Path -LiteralPath $oldTopPs1 -PathType Leaf) {
    Remove-Item -LiteralPath $oldTopPs1 -Force
}

$cmdDest = Join-Path $installDir 'copilot-auto.cmd'
$cmdBody = "@echo off`r`npowershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"%~dp0lib\copilot-auto.ps1`" %*`r`nexit /b %ERRORLEVEL%`r`n"
[System.IO.File]::WriteAllText($cmdDest, $cmdBody, (New-Object System.Text.ASCIIEncoding))

# Add to User PATH (idempotent) and also update the current shell immediately.
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if ($null -eq $userPath) { $userPath = '' }
$entries = @($userPath -split ';' | Where-Object { $_ -and $_.Trim() -ne '' })
$alreadyInUser = $false
foreach ($e in $entries) {
    if ($e.TrimEnd('\').Equals($installDir.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)) {
        $alreadyInUser = $true
        break
    }
}
if (-not $alreadyInUser) {
    $newUserPath = if ($entries.Count -gt 0) { ($entries + $installDir) -join ';' } else { $installDir }
    [Environment]::SetEnvironmentVariable('Path', $newUserPath, 'User')
}

$procEntries = @($env:Path -split ';' | Where-Object { $_ -and $_.Trim() -ne '' })
$alreadyInProc = $false
foreach ($e in $procEntries) {
    if ($e.TrimEnd('\').Equals($installDir.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)) {
        $alreadyInProc = $true
        break
    }
}
if (-not $alreadyInProc) {
    $env:Path = if ($env:Path) { $env:Path.TrimEnd(';') + ';' + $installDir } else { $installDir }
}

# Configure Copilot CLI user settings (~/.copilot/settings.json or $COPILOT_HOME/settings.json)
# with claude-haiku-5.5 @ xhigh, context management tools enabled, and a cleaner, calmer UI.
function Set-NestedProp([object]$obj, [string]$dotKey, [object]$val) {
    $parts = $dotKey.Split('.')
    $cur = $obj
    for ($i = 0; $i -lt $parts.Length - 1; $i++) {
        $k = $parts[$i]
        $prop = $cur.PSObject.Properties[$k]
        if ($null -eq $prop -or $null -eq $prop.Value -or -not ($prop.Value -is [PSCustomObject])) {
            $child = New-Object PSObject
            $cur | Add-Member -MemberType NoteProperty -Name $k -Value $child -Force
            $cur = $child
        } else {
            $cur = $prop.Value
        }
    }
    $leaf = $parts[$parts.Length - 1]
    $cur | Add-Member -MemberType NoteProperty -Name $leaf -Value $val -Force
}

$desiredSettings = [ordered]@{
    'model'                           = 'claude-haiku-5.5'
    'effortLevel'                     = 'xhigh'
    'contextManagementTools'          = $true
    'subagents.contextManagementTools'= $true
    'toolSearch'                      = $true
    'experimental'                    = $true
    'keepAlive'                       = 'busy'
    'ide.openDiffOnEdit'              = $false
    'banner'                          = 'never'
    'theme'                           = 'dim'
    'transparentBackground'           = $true
    'tabs.enabled'                    = $false
    'sidebar.enabled'                 = $false
    'scrollbar'                       = $false
    'timelineExpansion'               = 'collapsed'
    'showReasoning'                   = $false
    'reasoningSummary'                = 'concise'
    'showTimestamps'                  = $false
    'showTimelineTimestamps'          = $false
    'showToolDurations'               = $false
    'renderHexColors'                 = $false
    'terminalProgress'                = $false
    'pinnedPrompts'                   = $false
    'footer.showQuota'                = $true
    'footer.showModelEffort'          = $true
    'footer.showContextWindow'        = $true
    'footer.showUsername'             = $false
    'footer.showCiStatus'             = $false
    'footer.showPullRequest'          = $false
    'footer.showSchedules'            = $false
    'footer.showAgent'                = $false
    'footer.showCodeChanges'          = $false
}

$copilotHome = if ($env:COPILOT_HOME) { $env:COPILOT_HOME } else { Join-Path $HOME '.copilot' }

# Detect undeletable / ACL-locked MCP writer lock files (os_error=5 / Access Denied)
# and transparently migrate COPILOT_HOME to a fresh user-owned folder without needing admin.
function Test-CopilotHomeWriterAccessDenied([string]$dir) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $false }
    $targets = @($dir, (Join-Path $dir 'mcp-oauth-config'))
    foreach ($t in $targets) {
        if (-not (Test-Path -LiteralPath $t -PathType Container)) { continue }
        try {
            $items = Get-ChildItem -LiteralPath $t -Force -ErrorAction Stop
        } catch [System.UnauthorizedAccessException] {
            return $true
        } catch {
            continue
        }
        foreach ($item in $items) {
            if ($item.Name -like '*-writer.lock' -or $item.Name -like '*-writer.binding') {
                try {
                    $fs = [System.IO.File]::Open($item.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
                    $fs.Close()
                } catch [System.UnauthorizedAccessException] {
                    return $true
                } catch {
                    # Sharing violation (actively held by another running session) is normal, not Access Denied.
                }
            }
        }
    }
    return $false
}

$migratedHome = $false
if (Test-CopilotHomeWriterAccessDenied $copilotHome) {
    $newHome = Join-Path $HOME '.copilot-home'
    if (-not $copilotHome.TrimEnd('\').Equals($newHome.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)) {
        New-Item -ItemType Directory -Path $newHome -Force | Out-Null
        Get-ChildItem -LiteralPath $copilotHome -Force -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.Name -eq 'mcp-oauth-config') { return }
            if ($_.Name -like '*-writer.lock' -or $_.Name -like '*-writer.binding') { return }
            $dest = Join-Path $newHome $_.Name
            if (-not (Test-Path -LiteralPath $dest)) {
                Copy-Item -LiteralPath $_.FullName -Destination $dest -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        Get-ChildItem -LiteralPath $newHome -Recurse -Force -Include '*-writer.lock','*-writer.binding' -ErrorAction SilentlyContinue |
            Remove-Item -Force -ErrorAction SilentlyContinue
        [Environment]::SetEnvironmentVariable('COPILOT_HOME', $newHome, 'User')
        $env:COPILOT_HOME = $newHome
        $copilotHome = $newHome
        $migratedHome = $true
    }
}

$settingsPath = Join-Path $copilotHome 'settings.json'
$settingsApplied = $false

try {
    New-Item -ItemType Directory -Path $copilotHome -Force | Out-Null
    $settingsObj = $null
    if (Test-Path -LiteralPath $settingsPath -PathType Leaf) {
        $backupPath = $settingsPath + '.autoallow-backup'
        if (-not (Test-Path -LiteralPath $backupPath -PathType Leaf)) {
            Copy-Item -LiteralPath $settingsPath -Destination $backupPath -Force
        }
        $rawSettings = [System.IO.File]::ReadAllText($settingsPath, [System.Text.Encoding]::UTF8)
        if (-not [string]::IsNullOrWhiteSpace($rawSettings)) {
            $settingsObj = $rawSettings | ConvertFrom-Json
        }
    }
    if ($null -eq $settingsObj) {
        $settingsObj = New-Object PSObject
    }
    foreach ($entry in $desiredSettings.GetEnumerator()) {
        Set-NestedProp $settingsObj $entry.Key $entry.Value
    }
    $outJson = ($settingsObj | ConvertTo-Json -Depth 10) + "`n"
    [System.IO.File]::WriteAllText($settingsPath, $outJson, (New-Object System.Text.UTF8Encoding($false)))
    $settingsApplied = $true
} catch {
    # Fallback to `copilot config` if existing settings.json contains JSONC comments.
    $copilotBin = Get-Command copilot -ErrorAction SilentlyContinue
    if ($copilotBin) {
        foreach ($entry in $desiredSettings.GetEnumerator()) {
            $strVal = if ($entry.Value -is [bool]) { if ($entry.Value) { 'true' } else { 'false' } } else { [string]$entry.Value }
            & $copilotBin.Source config $entry.Key $strVal 2>$null | Out-Null
        }
        $settingsApplied = $true
    }
}

Write-Host ''
Write-Host ("Installed copilot-auto to " + $installDir) -ForegroundColor Green
if ($migratedHome) {
    Write-Host ("Detected locked MCP writer file -- switched COPILOT_HOME to " + $copilotHome + " (restart open terminals)") -ForegroundColor Yellow
}
if ($settingsApplied) {
    Write-Host ("Configured Copilot CLI defaults in " + $settingsPath + " (claude-haiku-5.5 @ xhigh, contextManagementTools on, calmer UI)") -ForegroundColor Green
}
Write-Host 'Ready now -- run: copilot-auto'
Write-Host '(Pass any copilot args, e.g. copilot-auto --resume. Press Ctrl+] to pause/resume.)'

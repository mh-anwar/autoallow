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

Write-Host ''
Write-Host ("Installed copilot-auto to " + $installDir) -ForegroundColor Green
Write-Host 'Ready now -- run: copilot-auto'
Write-Host '(Pass any copilot args, e.g. copilot-auto --resume. Press Ctrl+] to pause/resume.)'

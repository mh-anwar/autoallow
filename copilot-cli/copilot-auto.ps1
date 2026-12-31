# Wraps GitHub Copilot CLI in a Windows ConPTY and automatically presses "1"
# (Yes) on tool permission prompts -- without passing --allow-all / --yolo.
#
# Works in Windows PowerShell 5.1, PowerShell 7+, cmd (via copilot-auto.cmd),
# and Windows Terminal with zero third-party dependencies.
#
# Usage:
#   .\copilot-auto.ps1 [any copilot args...]
#   .\copilot-auto.cmd [any copilot args...]
#
# Wrapper options (stripped before forwarding args to copilot):
#   --auto-key=1           key to send (default: 1; also supports 2, y, enter, 1+enter)
#   --auto-trust           also press 1 on the startup "Do you trust this folder?" prompt
#   --auto-delay=250       ms to wait after a prompt appears before pressing (default: 250)
#   --auto-cmd=copilot     executable name or full path to wrap (default: copilot)
#   --auto-paused          start paused (press Ctrl+] anytime to toggle ON/PAUSED)
#   --auto-log=PATH        append timestamped approval events to PATH
#   --auto-debug=PATH      also dump matched/candidate screen snapshots to PATH
#   --auto-help            show this help and exit
#
# Environment variables (overridden by flags above):
#   COPILOT_AUTO_KEY, COPILOT_AUTO_TRUST, COPILOT_AUTO_DELAY_MS,
#   COPILOT_AUTO_CMD, COPILOT_AUTO_PAUSED, COPILOT_AUTO_LOG, COPILOT_AUTO_DEBUG
#
# Live control while running:
#   Ctrl+]                 pause / resume auto-approving (shown in window title)

# Intentionally NO param() block or [CmdletBinding()] so single-letter Copilot
# flags (-p, -i, -v, -h, -s, etc.) are never swallowed by PowerShell.

$ErrorActionPreference = 'Stop'

function Show-Usage {
    @"
copilot-auto: presses 1 (Yes) on Copilot CLI tool prompts without --allow-all.

Usage:
  copilot-auto [wrapper options] [copilot arguments...]

Wrapper options (not forwarded to copilot):
  --auto-key=VALUE     Key to send on prompts (default: 1; accepts 1, 2, y, enter, 1+enter)
  --auto-trust         Also press 1 on "Do you trust the files in this folder?"
  --auto-delay=MS      Settle delay before pressing, in ms (default: 250)
  --auto-cmd=COMMAND   Copilot binary or path to wrap (default: copilot)
  --auto-paused        Start paused; press Ctrl+] anytime to toggle ON / PAUSED
  --auto-log=PATH      Log each auto-approval to PATH
  --auto-debug=PATH    Write screen debug snapshots to PATH
  --auto-help          Show this message

Hotkeys while running:
  Ctrl+]               Toggle auto-approve ON / PAUSED (reflected in terminal title)
"@
}

function Parse-KeySpec([string]$spec) {
    if ([string]::IsNullOrEmpty($spec)) { return '1' }
    switch ($spec.ToLowerInvariant()) {
        'enter'   { return "`r" }
        'cr'      { return "`r" }
        '1+enter' { return "1`r" }
        '2+enter' { return "2`r" }
        'y+enter' { return "y`r" }
        default   { return $spec }
    }
}

function Parse-BoolEnv([string]$val) {
    if ([string]::IsNullOrEmpty($val)) { return $false }
    return @('1', 'true', 'yes', 'on') -contains $val.Trim().ToLowerInvariant()
}

function Quote-Win32Arg([string]$arg, [bool]$forCmd = $false) {
    if ($null -eq $arg -or $arg.Length -eq 0) { return '""' }
    $needsQuote = if ($forCmd) { $arg -match '[\s"&|<>^()%]' } else { $arg -match '[\s"]' }
    if (-not $needsQuote) { return $arg }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    for ($i = 0; $i -lt $arg.Length; $i++) {
        $ch = $arg[$i]
        if ($ch -eq '\') {
            $backslashes++
        } elseif ($ch -eq '"') {
            [void]$sb.Append('\', $backslashes * 2 + 1)
            [void]$sb.Append('"')
            $backslashes = 0
        } else {
            if ($backslashes -gt 0) {
                [void]$sb.Append('\', $backslashes)
                $backslashes = 0
            }
            [void]$sb.Append($ch)
        }
    }
    if ($backslashes -gt 0) { [void]$sb.Append('\', $backslashes * 2) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function Resolve-TargetCommand([string]$name, [string]$selfDir) {
    $selfPs1 = [System.IO.Path]::GetFullPath((Join-Path $selfDir 'copilot-auto.ps1'))
    $selfCmd = [System.IO.Path]::GetFullPath((Join-Path $selfDir 'copilot-auto.cmd'))

    if (Test-Path -LiteralPath $name -PathType Leaf) {
        return [System.IO.Path]::GetFullPath($name)
    }

    $candidates = @(Get-Command -Name $name -CommandType Application, ExternalScript -All -ErrorAction SilentlyContinue)
    $filtered = @()
    foreach ($c in $candidates) {
        $p = $c.Source
        if ([string]::IsNullOrEmpty($p)) { continue }
        $full = [System.IO.Path]::GetFullPath($p)
        if ($full.Equals($selfPs1, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($full.Equals($selfCmd, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $filtered += $full
    }

    if ($filtered.Count -eq 0) {
        throw "Could not find '$name' on PATH. Install GitHub Copilot CLI or pass --auto-cmd=C:\path\to\copilot.exe."
    }

    # Prefer native executables over batch shims, and batch shims over .ps1 scripts.
    foreach ($ext in @('.exe', '.com', '.cmd', '.bat', '.ps1')) {
        foreach ($f in $filtered) {
            if ([System.IO.Path]::GetExtension($f).Equals($ext, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $f
            }
        }
    }
    return $filtered[0]
}

function Build-CommandLine([string]$targetPath, [string[]]$passArgs) {
    $ext = [System.IO.Path]::GetExtension($targetPath).ToLowerInvariant()
    $isCmd = ($ext -eq '.cmd' -or $ext -eq '.bat')
    $quotedArgs = @()
    foreach ($a in $passArgs) { $quotedArgs += (Quote-Win32Arg $a $isCmd) }
    $argTail = ''
    if ($quotedArgs.Count -gt 0) { $argTail = ' ' + ($quotedArgs -join ' ') }

    if ($isCmd) {
        $comspec = $env:ComSpec
        if ([string]::IsNullOrEmpty($comspec)) { $comspec = 'cmd.exe' }
        $inner = (Quote-Win32Arg $targetPath $true) + $argTail
        return (Quote-Win32Arg $comspec $false) + ' /d /c "' + $inner + '"'
    }
    if ($ext -eq '.ps1') {
        $psExe = (Get-Process -Id $PID).Path
        return (Quote-Win32Arg $psExe $false) + ' -NoLogo -NoProfile -ExecutionPolicy Bypass -File ' + (Quote-Win32Arg $targetPath $false) + $argTail
    }
    return (Quote-Win32Arg $targetPath $false) + $argTail
}

# Defaults from environment variables
$keySpec     = if ($env:COPILOT_AUTO_KEY) { $env:COPILOT_AUTO_KEY } else { '1' }
$trustFolder = Parse-BoolEnv $env:COPILOT_AUTO_TRUST
$delayMs     = if ($env:COPILOT_AUTO_DELAY_MS) { [int]$env:COPILOT_AUTO_DELAY_MS } else { 250 }
$targetCmd   = if ($env:COPILOT_AUTO_CMD) { $env:COPILOT_AUTO_CMD } else { 'copilot' }
$startPaused = Parse-BoolEnv $env:COPILOT_AUTO_PAUSED
$logPath     = if ($env:COPILOT_AUTO_LOG) { $env:COPILOT_AUTO_LOG } else { '' }
$debugPath   = if ($env:COPILOT_AUTO_DEBUG) { $env:COPILOT_AUTO_DEBUG } else { '' }

$copilotArgs = New-Object System.Collections.Generic.List[string]
for ($i = 0; $i -lt $args.Count; $i++) {
    $a = [string]$args[$i]
    if ($a -eq '--auto-help') {
        Show-Usage
        exit 0
    } elseif ($a -eq '--auto-trust') {
        $trustFolder = $true
    } elseif ($a -eq '--auto-paused') {
        $startPaused = $true
    } elseif ($a.StartsWith('--auto-key=')) {
        $keySpec = $a.Substring('--auto-key='.Length)
    } elseif ($a.StartsWith('--auto-delay=')) {
        $delayMs = [int]$a.Substring('--auto-delay='.Length)
    } elseif ($a.StartsWith('--auto-cmd=')) {
        $targetCmd = $a.Substring('--auto-cmd='.Length)
    } elseif ($a.StartsWith('--auto-log=')) {
        $logPath = $a.Substring('--auto-log='.Length)
    } elseif ($a.StartsWith('--auto-debug=')) {
        $debugPath = $a.Substring('--auto-debug='.Length)
    } else {
        [void]$copilotArgs.Add($a)
    }
}

$sendText = Parse-KeySpec $keySpec
$resolvedTarget = Resolve-TargetCommand $targetCmd $PSScriptRoot
$commandLine = Build-CommandLine $resolvedTarget ($copilotArgs.ToArray())

# Strict C# 5.0 so Add-Type compiles cleanly in Windows PowerShell 5.1 (.NET 4.x)
# as well as PowerShell 7+ (.NET 6/8/9).
if (-not ('CopilotAuto.ConPtyRunner' -as [type])) {
    $csharp = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace CopilotAuto
{
    public sealed class Options
    {
        public string CommandLine;
        public string WorkingDirectory;
        public string SendKey;
        public int DelayMs;
        public bool AutoTrustFolder;
        public bool StartPaused;
        public string LogPath;
        public string DebugPath;
    }

    // Minimal VT100/xterm virtual screen so we inspect what is actually visible
    // on screen right now (immune to ConPTY cursor-jump repaints and old scrollback).
    public sealed class VirtualScreen
    {
        private enum State { Normal, Esc, Csi, Osc, OscEsc, Str, StrEsc, Charset }

        private int _cols;
        private int _rows;
        private int _row;
        private int _col;
        private int _savedRow;
        private int _savedCol;
        private bool _pendingWrap;
        private char[,] _grid;
        private State _state = State.Normal;
        private readonly StringBuilder _csi = new StringBuilder(64);
        private readonly Decoder _utf8 = Encoding.UTF8.GetDecoder();
        private readonly char[] _charBuf = new char[8192];

        public VirtualScreen(int cols, int rows)
        {
            _cols = Math.Max(20, cols);
            _rows = Math.Max(5, rows);
            _grid = new char[_rows, _cols];
            ClearAll();
        }

        public void Resize(int newCols, int newRows)
        {
            newCols = Math.Max(20, newCols);
            newRows = Math.Max(5, newRows);
            if (newCols == _cols && newRows == _rows) return;
            char[,] next = new char[newRows, newCols];
            Fill(next, newRows, newCols, ' ');
            int copyRows = Math.Min(_rows, newRows);
            int copyCols = Math.Min(_cols, newCols);
            for (int r = 0; r < copyRows; r++)
            {
                for (int c = 0; c < copyCols; c++)
                {
                    next[r, c] = _grid[r, c];
                }
            }
            _grid = next;
            _rows = newRows;
            _cols = newCols;
            _row = Clamp(_row, 0, _rows - 1);
            _col = Clamp(_col, 0, _cols - 1);
            _pendingWrap = false;
        }

        public void Feed(byte[] bytes, int count)
        {
            if (count <= 0) return;
            int offset = 0;
            while (offset < count)
            {
                int chunk = Math.Min(count - offset, _charBuf.Length / 2);
                int chars = _utf8.GetChars(bytes, offset, chunk, _charBuf, 0, false);
                for (int i = 0; i < chars; i++)
                {
                    FeedChar(_charBuf[i]);
                }
                offset += chunk;
            }
        }

        public string[] GetLines()
        {
            string[] lines = new string[_rows];
            char[] buf = new char[_cols];
            for (int r = 0; r < _rows; r++)
            {
                int end = _cols;
                while (end > 0 && _grid[r, end - 1] == ' ') end--;
                for (int c = 0; c < end; c++) buf[c] = _grid[r, c];
                lines[r] = new string(buf, 0, end);
            }
            return lines;
        }

        private void FeedChar(char ch)
        {
            switch (_state)
            {
                case State.Normal:
                    if (ch == '\x1b') { _state = State.Esc; return; }
                    if (ch == '\r') { _col = 0; _pendingWrap = false; return; }
                    if (ch == '\n') { _pendingWrap = false; LineFeed(); return; }
                    if (ch == '\b') { _pendingWrap = false; if (_col > 0) _col--; return; }
                    if (ch == '\t')
                    {
                        _pendingWrap = false;
                        _col = Math.Min(_cols - 1, ((_col / 8) + 1) * 8);
                        return;
                    }
                    if (ch >= ' ')
                    {
                        if (_pendingWrap)
                        {
                            _col = 0;
                            LineFeed();
                            _pendingWrap = false;
                        }
                        _grid[_row, _col] = ch;
                        if (_col + 1 >= _cols) _pendingWrap = true;
                        else _col++;
                    }
                    return;

                case State.Esc:
                    if (ch == '[') { _csi.Length = 0; _state = State.Csi; return; }
                    if (ch == ']') { _state = State.Osc; return; }
                    if (ch == 'P' || ch == '_' || ch == '^') { _state = State.Str; return; }
                    if (ch == '(' || ch == ')' || ch == '*' || ch == '+') { _state = State.Charset; return; }
                    if (ch == '7') { _savedRow = _row; _savedCol = _col; _state = State.Normal; return; }
                    if (ch == '8')
                    {
                        _row = Clamp(_savedRow, 0, _rows - 1);
                        _col = Clamp(_savedCol, 0, _cols - 1);
                        _pendingWrap = false;
                        _state = State.Normal;
                        return;
                    }
                    if (ch == 'M') { _pendingWrap = false; if (_row > 0) _row--; _state = State.Normal; return; }
                    if (ch == 'c') { ClearAll(); _row = 0; _col = 0; _pendingWrap = false; _state = State.Normal; return; }
                    _state = State.Normal;
                    return;

                case State.Charset:
                    _state = State.Normal;
                    return;

                case State.Osc:
                    if (ch == '\x07') { _state = State.Normal; return; }
                    if (ch == '\x1b') { _state = State.OscEsc; return; }
                    return;

                case State.OscEsc:
                    if (ch == '\\') { _state = State.Normal; return; }
                    _state = State.Osc;
                    return;

                case State.Str:
                    if (ch == '\x1b') { _state = State.StrEsc; return; }
                    return;

                case State.StrEsc:
                    if (ch == '\\') { _state = State.Normal; return; }
                    _state = State.Str;
                    return;

                case State.Csi:
                    if (ch >= 0x40 && ch <= 0x7E)
                    {
                        HandleCsi(_csi.ToString(), ch);
                        _state = State.Normal;
                    }
                    else if (_csi.Length < 64)
                    {
                        _csi.Append(ch);
                    }
                    return;
            }
        }

        private void HandleCsi(string raw, char final)
        {
            char prefix = (raw.Length > 0 && (raw[0] == '?' || raw[0] == '>' || raw[0] == '<' || raw[0] == '=' || raw[0] == '!')) ? raw[0] : '\0';
            string paramStr = prefix != '\0' ? raw.Substring(1) : raw;
            int[] p = ParseParams(paramStr);

            if (prefix != '\0')
            {
                if (prefix == '?' && (final == 'h' || final == 'l'))
                {
                    for (int i = 0; i < p.Length; i++)
                    {
                        if (p[i] == 1049 || p[i] == 1047 || p[i] == 47)
                        {
                            ClearAll();
                            _row = 0;
                            _col = 0;
                            _pendingWrap = false;
                        }
                    }
                }
                return;
            }

            switch (final)
            {
                case 'H':
                case 'f':
                    _row = Clamp(At1(p, 0) - 1, 0, _rows - 1);
                    _col = Clamp(At1(p, 1) - 1, 0, _cols - 1);
                    _pendingWrap = false;
                    break;
                case 'A':
                    _row = Clamp(_row - At1(p, 0), 0, _rows - 1);
                    _pendingWrap = false;
                    break;
                case 'B':
                case 'e':
                    _row = Clamp(_row + At1(p, 0), 0, _rows - 1);
                    _pendingWrap = false;
                    break;
                case 'C':
                case 'a':
                    _col = Clamp(_col + At1(p, 0), 0, _cols - 1);
                    _pendingWrap = false;
                    break;
                case 'D':
                    _col = Clamp(_col - At1(p, 0), 0, _cols - 1);
                    _pendingWrap = false;
                    break;
                case 'E':
                    _row = Clamp(_row + At1(p, 0), 0, _rows - 1);
                    _col = 0;
                    _pendingWrap = false;
                    break;
                case 'F':
                    _row = Clamp(_row - At1(p, 0), 0, _rows - 1);
                    _col = 0;
                    _pendingWrap = false;
                    break;
                case 'G':
                case '`':
                    _col = Clamp(At1(p, 0) - 1, 0, _cols - 1);
                    _pendingWrap = false;
                    break;
                case 'd':
                    _row = Clamp(At1(p, 0) - 1, 0, _rows - 1);
                    _pendingWrap = false;
                    break;
                case 'J':
                    ClearDisplay(At0(p, 0));
                    break;
                case 'K':
                    ClearLine(At0(p, 0));
                    break;
                case 'X':
                    {
                        int n = At1(p, 0);
                        int end = Math.Min(_cols, _col + n);
                        for (int c = _col; c < end; c++) _grid[_row, c] = ' ';
                        break;
                    }
                case 'L':
                    InsertLines(At1(p, 0));
                    break;
                case 'M':
                    DeleteLines(At1(p, 0));
                    break;
                case 's':
                    _savedRow = _row;
                    _savedCol = _col;
                    break;
                case 'u':
                    _row = Clamp(_savedRow, 0, _rows - 1);
                    _col = Clamp(_savedCol, 0, _cols - 1);
                    _pendingWrap = false;
                    break;
            }
        }

        private void LineFeed()
        {
            if (_row + 1 < _rows)
            {
                _row++;
                return;
            }
            for (int r = 0; r < _rows - 1; r++)
            {
                for (int c = 0; c < _cols; c++) _grid[r, c] = _grid[r + 1, c];
            }
            ClearRow(_rows - 1);
        }

        private void InsertLines(int count)
        {
            count = Math.Min(count, _rows - _row);
            for (int r = _rows - 1; r >= _row + count; r--)
            {
                for (int c = 0; c < _cols; c++) _grid[r, c] = _grid[r - count, c];
            }
            for (int r = _row; r < _row + count; r++) ClearRow(r);
        }

        private void DeleteLines(int count)
        {
            count = Math.Min(count, _rows - _row);
            for (int r = _row; r < _rows - count; r++)
            {
                for (int c = 0; c < _cols; c++) _grid[r, c] = _grid[r + count, c];
            }
            for (int r = _rows - count; r < _rows; r++) ClearRow(r);
        }

        private void ClearDisplay(int mode)
        {
            if (mode == 2 || mode == 3)
            {
                ClearAll();
                return;
            }
            if (mode == 0)
            {
                for (int c = _col; c < _cols; c++) _grid[_row, c] = ' ';
                for (int r = _row + 1; r < _rows; r++) ClearRow(r);
                return;
            }
            if (mode == 1)
            {
                for (int r = 0; r < _row; r++) ClearRow(r);
                for (int c = 0; c <= _col && c < _cols; c++) _grid[_row, c] = ' ';
            }
        }

        private void ClearLine(int mode)
        {
            if (mode == 2) { ClearRow(_row); return; }
            if (mode == 0) { for (int c = _col; c < _cols; c++) _grid[_row, c] = ' '; return; }
            if (mode == 1) { for (int c = 0; c <= _col && c < _cols; c++) _grid[_row, c] = ' '; }
        }

        private void ClearRow(int r)
        {
            for (int c = 0; c < _cols; c++) _grid[r, c] = ' ';
        }

        private void ClearAll()
        {
            Fill(_grid, _rows, _cols, ' ');
        }

        private static void Fill(char[,] g, int rows, int cols, char ch)
        {
            for (int r = 0; r < rows; r++)
                for (int c = 0; c < cols; c++)
                    g[r, c] = ch;
        }

        private static int[] ParseParams(string s)
        {
            if (string.IsNullOrEmpty(s)) return new int[0];
            string[] parts = s.Split(';');
            int[] result = new int[parts.Length];
            for (int i = 0; i < parts.Length; i++)
            {
                int val = 0;
                for (int j = 0; j < parts[i].Length; j++)
                {
                    char ch = parts[i][j];
                    if (ch >= '0' && ch <= '9') val = val * 10 + (ch - '0');
                }
                result[i] = val;
            }
            return result;
        }

        private static int At0(int[] p, int idx)
        {
            return idx < p.Length ? p[idx] : 0;
        }

        private static int At1(int[] p, int idx)
        {
            int v = idx < p.Length ? p[idx] : 0;
            return v <= 0 ? 1 : v;
        }

        private static int Clamp(int v, int min, int max)
        {
            if (v < min) return min;
            if (v > max) return max;
            return v;
        }
    }

    public sealed class PromptMatch
    {
        public string Kind;
        public string Fingerprint;
        public string Preview;
    }

    // Detects active GitHub Copilot CLI tool-permission prompts while ignoring
    // model pickers, ask_user menus, plan reviews, and quoted text in chat history.
    public static class PromptDetector
    {
        private static readonly Regex Option1Yes = new Regex(
            @"^\s*(?:[\u2502\u2503|]\s*)?(?:[\u276F>\u25B8\u25B6\u25CF\u2022*]\s*)?1\.\s*Yes\b",
            RegexOptions.Compiled);

        private static readonly Regex NoOption = new Regex(
            @"^\s*(?:[\u2502\u2503|]\s*)?(?:[\u276F>\u25B8\u25B6\u25CF\u2022*]\s*)?[234]\.\s*No\b",
            RegexOptions.Compiled | RegexOptions.Multiline);

        private static readonly Regex PlanReview = new Regex(
            @"(?:keep\s+planning|edit\s+(?:the\s+)?plan|reject\s+(?:the\s+)?plan|approve\s+(?:the\s+)?plan)",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex TellCopilotDifferently = new Regex(
            @"No,\s*and\s+tell\s+Copilot\s+what\s+to\s+do\s+differently",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex YesAndApprove = new Regex(
            @"2\.\s*(?:Yes,\s*(?:and\s+)?(?:approve|allow|don't\s+ask|always)|Allow\s+.*\b(?:session|repo|folder|directory|command|tool))",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex NumberKeysFooter = new Regex(
            @"Confirm\s+with\s+number\s+keys",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex PermissionHeader = new Regex(
            @"(?:Do\s+you\s+want\s+to\s+(?:run|allow|edit|create|write|delete|read|fetch|execute|use|apply|make)|Allow\s+Copilot\s+to\b|Permission\s+(?:required|request))",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex FolderTrust = new Regex(
            @"(?:Do\s+you\s+trust\s+the\s+files\s+in\s+this\s+folder|remember\s+this\s+folder\s+for\s+future\s+sessions)",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex SpinnerChars = new Regex(
            @"[\u2800-\u28FF\u25DC-\u25DF\u25D0-\u25D3]",
            RegexOptions.Compiled);

        public static PromptMatch Detect(string[] lines, bool allowFolderTrust)
        {
            if (lines == null || lines.Length == 0) return null;

            int lastNonEmpty = -1;
            for (int i = lines.Length - 1; i >= 0; i--)
            {
                if (!string.IsNullOrEmpty(lines[i]) && lines[i].Trim().Length > 0)
                {
                    lastNonEmpty = i;
                    break;
                }
            }
            if (lastNonEmpty < 0) return null;

            // Active Ink prompts always appear near the bottom of the screen.
            int minRow = Math.Max(0, lastNonEmpty - 14);
            int opt1Row = -1;
            for (int i = lastNonEmpty; i >= minRow; i--)
            {
                if (Option1Yes.IsMatch(lines[i]))
                {
                    opt1Row = i;
                    break;
                }
            }
            if (opt1Row < 0) return null;

            int aboveStart = Math.Max(0, opt1Row - 10);
            string above = JoinRange(lines, aboveStart, opt1Row - 1);
            string below = JoinRange(lines, opt1Row, lastNonEmpty);

            // Folder trust prompt is handled separately and opt-in.
            if (FolderTrust.IsMatch(above) || FolderTrust.IsMatch(below))
            {
                if (!allowFolderTrust || !NoOption.IsMatch(below)) return null;
                return MakeMatch("folder-trust", lines, aboveStart, opt1Row, lastNonEmpty);
            }

            // Never auto-approve plan reviews.
            if (PlanReview.IsMatch(above) || PlanReview.IsMatch(below)) return null;

            // Must have an explicit numbered No option below 1. Yes.
            if (!NoOption.IsMatch(below)) return null;

            bool matched =
                TellCopilotDifferently.IsMatch(below) ||
                YesAndApprove.IsMatch(below) ||
                (NumberKeysFooter.IsMatch(below) && PermissionHeader.IsMatch(above));

            if (!matched) return null;

            return MakeMatch("tool-permission", lines, aboveStart, opt1Row, lastNonEmpty);
        }

        private static PromptMatch MakeMatch(string kind, string[] lines, int aboveStart, int opt1Row, int lastNonEmpty)
        {
            StringBuilder fp = new StringBuilder();
            string preview = "";
            for (int i = aboveStart; i <= lastNonEmpty; i++)
            {
                string cleaned = SpinnerChars.Replace(lines[i], "").Trim();
                if (cleaned.Length == 0) continue;
                fp.Append(cleaned).Append('\n');
                if (i < opt1Row && preview.Length == 0 && !IsBoxBorder(cleaned))
                {
                    preview = cleaned;
                }
            }
            if (preview.Length == 0) preview = lines[opt1Row].Trim();
            if (preview.Length > 120) preview = preview.Substring(0, 120);

            PromptMatch m = new PromptMatch();
            m.Kind = kind;
            m.Fingerprint = fp.ToString();
            m.Preview = preview;
            return m;
        }

        private static bool IsBoxBorder(string s)
        {
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                if (c != '-' && c != '_' && c != '=' &&
                    c != '\u2500' && c != '\u2501' && c != '\u2502' && c != '\u2503' &&
                    c != '\u250C' && c != '\u2510' && c != '\u2514' && c != '\u2518' &&
                    c != '\u256D' && c != '\u256E' && c != '\u256F' && c != '\u2570' &&
                    c != ' ')
                {
                    return false;
                }
            }
            return true;
        }

        private static string JoinRange(string[] lines, int from, int to)
        {
            if (to < from) return "";
            StringBuilder sb = new StringBuilder();
            for (int i = from; i <= to; i++)
            {
                if (sb.Length > 0) sb.Append('\n');
                sb.Append(lines[i]);
            }
            return sb.ToString();
        }
    }

    public static class ConPtyRunner
    {
        private const int STD_INPUT_HANDLE = -10;
        private const int STD_OUTPUT_HANDLE = -11;

        private const uint ENABLE_PROCESSED_INPUT = 0x0001;
        private const uint ENABLE_LINE_INPUT = 0x0002;
        private const uint ENABLE_ECHO_INPUT = 0x0004;
        private const uint ENABLE_VIRTUAL_TERMINAL_INPUT = 0x0200;

        private const uint ENABLE_PROCESSED_OUTPUT = 0x0001;
        private const uint ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004;

        private const uint EXTENDED_STARTUPINFO_PRESENT = 0x00080000;
        private const int PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE = 0x00020016;
        private const uint INFINITE = 0xFFFFFFFF;
        private const uint UTF8_CP = 65001;

        [StructLayout(LayoutKind.Sequential)]
        private struct COORD { public short X; public short Y; }

        [StructLayout(LayoutKind.Sequential)]
        private struct SMALL_RECT { public short Left; public short Top; public short Right; public short Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        private struct CONSOLE_SCREEN_BUFFER_INFO
        {
            public COORD dwSize;
            public COORD dwCursorPosition;
            public ushort wAttributes;
            public SMALL_RECT srWindow;
            public COORD dwMaximumWindowSize;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct STARTUPINFO
        {
            public int cb;
            public IntPtr lpReserved;
            public IntPtr lpDesktop;
            public IntPtr lpTitle;
            public int dwX;
            public int dwY;
            public int dwXSize;
            public int dwYSize;
            public int dwXCountChars;
            public int dwYCountChars;
            public int dwFillAttribute;
            public int dwFlags;
            public short wShowWindow;
            public short cbReserved2;
            public IntPtr lpReserved2;
            public IntPtr hStdInput;
            public IntPtr hStdOutput;
            public IntPtr hStdError;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct STARTUPINFOEX
        {
            public STARTUPINFO StartupInfo;
            public IntPtr lpAttributeList;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PROCESS_INFORMATION
        {
            public IntPtr hProcess;
            public IntPtr hThread;
            public int dwProcessId;
            public int dwThreadId;
        }

        private delegate bool ConsoleCtrlHandler(uint ctrlType);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GetStdHandle(int nStdHandle);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);

        [DllImport("kernel32.dll")]
        private static extern uint GetConsoleCP();

        [DllImport("kernel32.dll")]
        private static extern uint GetConsoleOutputCP();

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetConsoleCP(uint wCodePageID);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetConsoleOutputCP(uint wCodePageID);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetConsoleScreenBufferInfo(IntPtr hConsoleOutput, out CONSOLE_SCREEN_BUFFER_INFO lpInfo);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CreatePipe(out IntPtr hReadPipe, out IntPtr hWritePipe, IntPtr lpPipeAttributes, int nSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern int CreatePseudoConsole(COORD size, IntPtr hInput, IntPtr hOutput, uint dwFlags, out IntPtr phPC);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern int ResizePseudoConsole(IntPtr hPC, COORD size);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern void ClosePseudoConsole(IntPtr hPC);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool InitializeProcThreadAttributeList(IntPtr lpAttributeList, int dwAttributeCount, int dwFlags, ref IntPtr lpSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool UpdateProcThreadAttribute(
            IntPtr lpAttributeList, uint dwFlags, IntPtr Attribute,
            IntPtr lpValue, IntPtr cbSize, IntPtr lpPreviousValue, IntPtr lpReturnSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern void DeleteProcThreadAttributeList(IntPtr lpAttributeList);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool CreateProcessW(
            string lpApplicationName, StringBuilder lpCommandLine,
            IntPtr lpProcessAttributes, IntPtr lpThreadAttributes,
            bool bInheritHandles, uint dwCreationFlags,
            IntPtr lpEnvironment, string lpCurrentDirectory,
            ref STARTUPINFOEX lpStartupInfo, out PROCESS_INFORMATION lpProcessInformation);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CloseHandle(IntPtr hObject);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool ReadFile(IntPtr hFile, byte[] lpBuffer, uint nNumberOfBytesToRead, out uint lpNumberOfBytesRead, IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool WriteFile(IntPtr hFile, byte[] lpBuffer, uint nNumberOfBytesToWrite, out uint lpNumberOfBytesWritten, IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool CancelIoEx(IntPtr hFile, IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetConsoleCtrlHandler(ConsoleCtrlHandler handler, bool add);

        public static int Run(Options opts)
        {
            IntPtr hStdIn = GetStdHandle(STD_INPUT_HANDLE);
            IntPtr hStdOut = GetStdHandle(STD_OUTPUT_HANDLE);

            uint origInMode = 0;
            uint origOutMode = 0;
            bool hasInMode = GetConsoleMode(hStdIn, out origInMode);
            bool hasOutMode = GetConsoleMode(hStdOut, out origOutMode);
            uint origInCP = GetConsoleCP();
            uint origOutCP = GetConsoleOutputCP();

            IntPtr ptyInRead = IntPtr.Zero;
            IntPtr ptyInWrite = IntPtr.Zero;
            IntPtr ptyOutRead = IntPtr.Zero;
            IntPtr ptyOutWrite = IntPtr.Zero;
            IntPtr hPC = IntPtr.Zero;
            IntPtr attrList = IntPtr.Zero;
            bool attrListInit = false;
            PROCESS_INFORMATION pi = new PROCESS_INFORMATION();
            bool ctrlHandlerAdded = false;

            ConsoleCtrlHandler ctrlHandler = delegate(uint ctrlType)
            {
                // Ignore Ctrl+C / Ctrl+Break in the wrapper while the child owns the PTY.
                return ctrlType == 0 || ctrlType == 1;
            };

            try
            {
                SetConsoleCP(UTF8_CP);
                SetConsoleOutputCP(UTF8_CP);
                if (hasOutMode)
                {
                    SetConsoleMode(hStdOut, origOutMode | ENABLE_PROCESSED_OUTPUT | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
                }
                if (hasInMode)
                {
                    uint rawIn = (origInMode & ~(ENABLE_PROCESSED_INPUT | ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT)) | ENABLE_VIRTUAL_TERMINAL_INPUT;
                    SetConsoleMode(hStdIn, rawIn);
                }
                ctrlHandlerAdded = SetConsoleCtrlHandler(ctrlHandler, true);

                COORD size = GetWindowSize(hStdOut);
                if (!CreatePipe(out ptyInRead, out ptyInWrite, IntPtr.Zero, 0))
                    throw new IOException("CreatePipe(in) failed: " + Marshal.GetLastWin32Error());
                if (!CreatePipe(out ptyOutRead, out ptyOutWrite, IntPtr.Zero, 0))
                    throw new IOException("CreatePipe(out) failed: " + Marshal.GetLastWin32Error());

                int hr = CreatePseudoConsole(size, ptyInRead, ptyOutWrite, 0, out hPC);
                if (hr != 0)
                    throw new IOException("CreatePseudoConsole failed: 0x" + hr.ToString("X8"));

                // ConPTY holds its own references to the child ends; close ours now so EOF works cleanly.
                CloseHandle(ptyInRead); ptyInRead = IntPtr.Zero;
                CloseHandle(ptyOutWrite); ptyOutWrite = IntPtr.Zero;

                IntPtr listSize = IntPtr.Zero;
                InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref listSize);
                attrList = Marshal.AllocHGlobal(listSize);
                if (!InitializeProcThreadAttributeList(attrList, 1, 0, ref listSize))
                    throw new IOException("InitializeProcThreadAttributeList failed: " + Marshal.GetLastWin32Error());
                attrListInit = true;

                if (!UpdateProcThreadAttribute(
                        attrList, 0, (IntPtr)PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                        hPC, (IntPtr)IntPtr.Size, IntPtr.Zero, IntPtr.Zero))
                {
                    throw new IOException("UpdateProcThreadAttribute failed: " + Marshal.GetLastWin32Error());
                }

                STARTUPINFOEX si = new STARTUPINFOEX();
                si.StartupInfo.cb = Marshal.SizeOf(typeof(STARTUPINFOEX));
                si.lpAttributeList = attrList;

                StringBuilder cmdBuf = new StringBuilder(opts.CommandLine);
                if (!CreateProcessW(
                        null, cmdBuf, IntPtr.Zero, IntPtr.Zero, false,
                        EXTENDED_STARTUPINFO_PRESENT, IntPtr.Zero, opts.WorkingDirectory,
                        ref si, out pi))
                {
                    throw new IOException("CreateProcessW failed (" + Marshal.GetLastWin32Error() + "): " + opts.CommandLine);
                }

                object screenLock = new object();
                object writeInLock = new object();
                object writeOutLock = new object();
                VirtualScreen screen = new VirtualScreen(size.X, size.Y);

                int running = 1;
                int paused = opts.StartPaused ? 1 : 0;
                int approvedCount = 0;
                long lastUserInputTicks = 0;
                byte[] sendBytes = Encoding.UTF8.GetBytes(string.IsNullOrEmpty(opts.SendKey) ? "1" : opts.SendKey);

                Action updateTitle = delegate()
                {
                    if (!hasOutMode) return;
                    string status = Interlocked.CompareExchange(ref paused, 0, 0) != 0 ? "PAUSED" : "ON";
                    int count = Interlocked.CompareExchange(ref approvedCount, 0, 0);
                    string title = "copilot-auto [" + status + ", approved: " + count + "] (Ctrl+] toggle)";
                    byte[] osc = Encoding.UTF8.GetBytes("\x1b]0;" + title + "\x07");
                    lock (writeOutLock) { WriteAll(hStdOut, osc, osc.Length); }
                };

                Action<string, string> appendFile = delegate(string path, string text)
                {
                    if (string.IsNullOrEmpty(path)) return;
                    try
                    {
                        File.AppendAllText(path, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + " " + text + Environment.NewLine, Encoding.UTF8);
                    }
                    catch { }
                };

                updateTitle();

                // 1. Output thread: ConPTY -> host stdout + VirtualScreen
                Thread outThread = new Thread(delegate()
                {
                    byte[] buf = new byte[8192];
                    uint read;
                    while (ReadFile(ptyOutRead, buf, (uint)buf.Length, out read, IntPtr.Zero) && read > 0)
                    {
                        lock (writeOutLock) { WriteAll(hStdOut, buf, (int)read); }
                        lock (screenLock) { screen.Feed(buf, (int)read); }
                    }
                });
                outThread.IsBackground = true;
                outThread.Start();

                // 2. Input thread: host stdin -> ConPTY (intercepting Ctrl+] toggle)
                Thread inThread = new Thread(delegate()
                {
                    byte[] buf = new byte[4096];
                    uint read;
                    while (Interlocked.CompareExchange(ref running, 0, 0) != 0 &&
                           ReadFile(hStdIn, buf, (uint)buf.Length, out read, IntPtr.Zero) && read > 0)
                    {
                        int n = (int)read;
                        // Filter out Ctrl+] (0x1D) as live pause/resume toggle.
                        byte[] forward = new byte[n];
                        int outLen = 0;
                        bool toggled = false;
                        for (int i = 0; i < n; i++)
                        {
                            if (buf[i] == 0x1D)
                            {
                                int cur = Interlocked.CompareExchange(ref paused, 0, 0);
                                Interlocked.Exchange(ref paused, cur == 0 ? 1 : 0);
                                toggled = true;
                            }
                            else
                            {
                                forward[outLen++] = buf[i];
                            }
                        }
                        if (toggled)
                        {
                            bool nowPaused = Interlocked.CompareExchange(ref paused, 0, 0) != 0;
                            updateTitle();
                            appendFile(opts.LogPath, nowPaused ? "[paused]" : "[resumed]");
                        }
                        if (outLen > 0)
                        {
                            if (!IsTerminalQueryReply(forward, outLen))
                            {
                                Interlocked.Exchange(ref lastUserInputTicks, DateTime.UtcNow.Ticks);
                            }
                            lock (writeInLock) { WriteAll(ptyInWrite, forward, outLen); }
                        }
                    }
                });
                inThread.IsBackground = true;
                inThread.Start();

                // 3. Watcher thread: resize sync + prompt detection & auto-press
                Thread watchThread = new Thread(delegate()
                {
                    COORD curSize = size;
                    string activeFp = null;
                    long firstSeenMs = 0;
                    long lastSentMs = 0;
                    int attempts = 0;
                    int delayMs = Math.Max(50, opts.DelayMs);

                    while (Interlocked.CompareExchange(ref running, 0, 0) != 0)
                    {
                        Thread.Sleep(100);
                        if (Interlocked.CompareExchange(ref running, 0, 0) == 0) break;

                        COORD nowSize = GetWindowSize(hStdOut);
                        if (nowSize.X != curSize.X || nowSize.Y != curSize.Y)
                        {
                            curSize = nowSize;
                            ResizePseudoConsole(hPC, curSize);
                            lock (screenLock) { screen.Resize(curSize.X, curSize.Y); }
                        }

                        if (Interlocked.CompareExchange(ref paused, 0, 0) != 0) continue;

                        string[] snapshot;
                        lock (screenLock) { snapshot = screen.GetLines(); }

                        PromptMatch match = PromptDetector.Detect(snapshot, opts.AutoTrustFolder);
                        if (match == null)
                        {
                            activeFp = null;
                            attempts = 0;
                            continue;
                        }

                        long nowMs = DateTime.UtcNow.Ticks / TimeSpan.TicksPerMillisecond;
                        if (match.Fingerprint != activeFp)
                        {
                            activeFp = match.Fingerprint;
                            firstSeenMs = nowMs;
                            lastSentMs = 0;
                            attempts = 0;
                            if (!string.IsNullOrEmpty(opts.DebugPath))
                            {
                                appendFile(opts.DebugPath, "[detected " + match.Kind + "] " + match.Preview + "\n" + match.Fingerprint);
                            }
                        }

                        if (nowMs - firstSeenMs < delayMs) continue;

                        long lastUserMs = Interlocked.Read(ref lastUserInputTicks) / TimeSpan.TicksPerMillisecond;
                        // Give the user space if they just pressed keys (longer if pressed after prompt appeared).
                        long idleRequired = lastUserMs >= firstSeenMs ? 1500 : 500;
                        if (lastUserMs > 0 && nowMs - lastUserMs < idleRequired) continue;

                        // Retry conservatively if the exact same prompt is still sitting on screen.
                        long retryWait = attempts >= 3 ? 30000 : 1500;
                        if (attempts > 0 && nowMs - lastSentMs < retryWait) continue;

                        attempts++;
                        lastSentMs = nowMs;
                        lock (writeInLock) { WriteAll(ptyInWrite, sendBytes, sendBytes.Length); }
                        int count = Interlocked.Increment(ref approvedCount);
                        updateTitle();
                        appendFile(opts.LogPath, "[approved #" + count + " " + match.Kind + "] " + match.Preview);
                    }
                });
                watchThread.IsBackground = true;
                watchThread.Start();

                WaitForSingleObject(pi.hProcess, INFINITE);
                uint exitCode = 0;
                GetExitCodeProcess(pi.hProcess, out exitCode);

                Interlocked.Exchange(ref running, 0);
                // Closing the pseudo console flushes remaining child output and triggers EOF on ptyOutRead.
                ClosePseudoConsole(hPC);
                hPC = IntPtr.Zero;
                outThread.Join(2000);
                CancelIoEx(hStdIn, IntPtr.Zero);

                return (int)exitCode;
            }
            finally
            {
                if (pi.hThread != IntPtr.Zero) CloseHandle(pi.hThread);
                if (pi.hProcess != IntPtr.Zero) CloseHandle(pi.hProcess);
                if (attrListInit) DeleteProcThreadAttributeList(attrList);
                if (attrList != IntPtr.Zero) Marshal.FreeHGlobal(attrList);
                if (hPC != IntPtr.Zero) ClosePseudoConsole(hPC);
                if (ptyInRead != IntPtr.Zero) CloseHandle(ptyInRead);
                if (ptyInWrite != IntPtr.Zero) CloseHandle(ptyInWrite);
                if (ptyOutRead != IntPtr.Zero) CloseHandle(ptyOutRead);
                if (ptyOutWrite != IntPtr.Zero) CloseHandle(ptyOutWrite);

                if (ctrlHandlerAdded) SetConsoleCtrlHandler(ctrlHandler, false);
                GC.KeepAlive(ctrlHandler);

                if (hasInMode) SetConsoleMode(hStdIn, origInMode);
                if (hasOutMode) SetConsoleMode(hStdOut, origOutMode);
                if (origInCP != 0) SetConsoleCP(origInCP);
                if (origOutCP != 0) SetConsoleOutputCP(origOutCP);
            }
        }

        // Terminal replies like Cursor Position Report (\x1b[12;1R) or Device Attributes
        // (\x1b[?...c) arrive on stdin automatically and are not manual user typing.
        private static bool IsTerminalQueryReply(byte[] buf, int len)
        {
            if (len < 4 || buf[0] != 0x1B || buf[1] != (byte)'[') return false;
            byte last = buf[len - 1];
            if (last != (byte)'R' && last != (byte)'c') return false;
            for (int i = 2; i < len - 1; i++)
            {
                byte b = buf[i];
                if (!((b >= (byte)'0' && b <= (byte)'9') || b == (byte)';' || b == (byte)'?' || b == (byte)'>'))
                    return false;
            }
            return true;
        }

        private static COORD GetWindowSize(IntPtr hStdOut)
        {
            CONSOLE_SCREEN_BUFFER_INFO info;
            if (GetConsoleScreenBufferInfo(hStdOut, out info))
            {
                short w = (short)(info.srWindow.Right - info.srWindow.Left + 1);
                short h = (short)(info.srWindow.Bottom - info.srWindow.Top + 1);
                if (w > 0 && h > 0)
                {
                    COORD c;
                    c.X = w;
                    c.Y = h;
                    return c;
                }
            }
            COORD fallback;
            fallback.X = 120;
            fallback.Y = 30;
            return fallback;
        }

        private static void WriteAll(IntPtr handle, byte[] buf, int len)
        {
            int offset = 0;
            while (offset < len)
            {
                byte[] slice = offset == 0 ? buf : CopySlice(buf, offset, len - offset);
                uint written;
                if (!WriteFile(handle, slice, (uint)(len - offset), out written, IntPtr.Zero) || written == 0)
                    break;
                offset += (int)written;
            }
        }

        private static byte[] CopySlice(byte[] src, int offset, int count)
        {
            byte[] dst = new byte[count];
            Buffer.BlockCopy(src, offset, dst, 0, count);
            return dst;
        }
    }
}
'@
    Add-Type -TypeDefinition $csharp -Language CSharp
}

$opts = New-Object CopilotAuto.Options
$opts.CommandLine      = $commandLine
$opts.WorkingDirectory = (Get-Location).Path
$opts.SendKey          = $sendText
$opts.DelayMs          = $delayMs
$opts.AutoTrustFolder  = $trustFolder
$opts.StartPaused      = $startPaused
$opts.LogPath          = $logPath
$opts.DebugPath        = $debugPath

$code = [CopilotAuto.ConPtyRunner]::Run($opts)
exit $code

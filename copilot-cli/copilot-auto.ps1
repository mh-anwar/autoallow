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
using System.Globalization;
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

    // VT100/xterm virtual screen matching Windows ConPTY output so we inspect what is
    // actually visible on screen right now (immune to cursor-jump repaints, scroll up/down,
    // REP erases, scroll regions, alt-screen switches, and old scrollback).
    public sealed class VirtualScreen
    {
        private enum State { Normal, Esc, Csi, Osc, OscEsc, Str, StrEsc, Charset }

        private int _cols;
        private int _rows;
        private int _row;
        private int _col;
        private int _savedRow;
        private int _savedCol;
        private int _scrollTop;
        private int _scrollBottom;
        private bool _pendingWrap;
        private char _lastGraphicChar = ' ';
        private char[,] _grid;

        private bool _inAltScreen;
        private char[,] _mainGrid;
        private int _mainRow;
        private int _mainCol;
        private int _mainScrollTop;
        private int _mainScrollBottom;
        private bool _mainPendingWrap;

        private State _state = State.Normal;
        private readonly StringBuilder _csi = new StringBuilder(64);
        private readonly Decoder _utf8 = Encoding.UTF8.GetDecoder();
        private readonly char[] _charBuf = new char[8192];

        public VirtualScreen(int cols, int rows)
        {
            _cols = Math.Max(20, cols);
            _rows = Math.Max(5, rows);
            _scrollTop = 0;
            _scrollBottom = _rows - 1;
            _grid = new char[_rows, _cols];
            ClearAll();
        }

        public void Resize(int newCols, int newRows)
        {
            newCols = Math.Max(20, newCols);
            newRows = Math.Max(5, newRows);
            if (newCols == _cols && newRows == _rows) return;
            _grid = ResizeGrid(_grid, _rows, _cols, newRows, newCols);
            if (_mainGrid != null)
            {
                _mainGrid = ResizeGrid(_mainGrid, _rows, _cols, newRows, newCols);
                _mainRow = Clamp(_mainRow, 0, newRows - 1);
                _mainCol = Clamp(_mainCol, 0, newCols - 1);
                _mainScrollTop = 0;
                _mainScrollBottom = newRows - 1;
            }
            _rows = newRows;
            _cols = newCols;
            _scrollTop = 0;
            _scrollBottom = _rows - 1;
            _row = Clamp(_row, 0, _rows - 1);
            _col = Clamp(_col, 0, _cols - 1);
            _savedRow = Clamp(_savedRow, 0, _rows - 1);
            _savedCol = Clamp(_savedCol, 0, _cols - 1);
            _pendingWrap = false;
        }

        private static char[,] ResizeGrid(char[,] oldGrid, int oldRows, int oldCols, int newRows, int newCols)
        {
            char[,] next = new char[newRows, newCols];
            Fill(next, newRows, newCols, ' ');
            int copyRows = Math.Min(oldRows, newRows);
            int copyCols = Math.Min(oldCols, newCols);
            for (int r = 0; r < copyRows; r++)
            {
                for (int c = 0; c < copyCols; c++)
                {
                    next[r, c] = oldGrid[r, c];
                }
            }
            return next;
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
                int len = 0;
                for (int c = 0; c < _cols; c++)
                {
                    char ch = _grid[r, c];
                    if (ch != '\0') buf[len++] = ch;
                }
                while (len > 0 && buf[len - 1] == ' ') len--;
                lines[r] = new string(buf, 0, len);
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
                    if (ch == '\n' || ch == '\v' || ch == '\f') { _pendingWrap = false; LineFeed(); return; }
                    if (ch == '\b') { _pendingWrap = false; if (_col > 0) _col--; return; }
                    if (ch == '\t')
                    {
                        _pendingWrap = false;
                        _col = Math.Min(_cols - 1, ((_col / 8) + 1) * 8);
                        return;
                    }
                    if (ch >= ' ' && ch != '\x7f')
                    {
                        WriteGraphic(ch);
                    }
                    return;

                case State.Esc:
                    if (ch == '\x1b') { return; }
                    if (ch == '[') { _csi.Length = 0; _state = State.Csi; return; }
                    if (ch == ']') { _state = State.Osc; return; }
                    if (ch == 'P' || ch == '_' || ch == '^' || ch == 'X') { _state = State.Str; return; }
                    if (ch == '(' || ch == ')' || ch == '*' || ch == '+' || ch == '#') { _state = State.Charset; return; }
                    if (ch == '7') { _savedRow = _row; _savedCol = _col; _state = State.Normal; return; }
                    if (ch == '8')
                    {
                        _row = Clamp(_savedRow, 0, _rows - 1);
                        _col = Clamp(_savedCol, 0, _cols - 1);
                        _pendingWrap = false;
                        _state = State.Normal;
                        return;
                    }
                    if (ch == 'D') { _pendingWrap = false; LineFeed(); _state = State.Normal; return; }
                    if (ch == 'E') { _pendingWrap = false; _col = 0; LineFeed(); _state = State.Normal; return; }
                    if (ch == 'M') { _pendingWrap = false; ReverseIndex(); _state = State.Normal; return; }
                    if (ch == 'c') { FullReset(); _state = State.Normal; return; }
                    _state = State.Normal;
                    return;

                case State.Charset:
                    _state = State.Normal;
                    return;

                case State.Osc:
                    if (ch == '\x07' || ch == '\x18' || ch == '\x1a') { _state = State.Normal; return; }
                    if (ch == '\x1b') { _state = State.OscEsc; return; }
                    return;

                case State.OscEsc:
                    if (ch == '\\') { _state = State.Normal; return; }
                    _state = State.Osc;
                    return;

                case State.Str:
                    if (ch == '\x18' || ch == '\x1a') { _state = State.Normal; return; }
                    if (ch == '\x1b') { _state = State.StrEsc; return; }
                    return;

                case State.StrEsc:
                    if (ch == '\\') { _state = State.Normal; return; }
                    _state = State.Str;
                    return;

                case State.Csi:
                    if (ch == '\x1b') { _state = State.Esc; return; }
                    if (ch == '\x18' || ch == '\x1a') { _state = State.Normal; return; }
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

        private void WriteGraphic(char ch)
        {
            if (IsZeroWidth(ch)) return;

            if (!char.IsSurrogate(ch)) _lastGraphicChar = ch;

            if (IsWideBmp(ch))
            {
                if (_pendingWrap || _col + 1 >= _cols)
                {
                    if (!_pendingWrap && _col < _cols) _grid[_row, _col] = ' ';
                    _col = 0;
                    LineFeed();
                    _pendingWrap = false;
                }
                _grid[_row, _col] = ch;
                _grid[_row, _col + 1] = '\0';
                if (_col + 2 >= _cols)
                {
                    _col = _cols - 1;
                    _pendingWrap = true;
                }
                else
                {
                    _col += 2;
                }
                return;
            }

            if (_pendingWrap)
            {
                _col = 0;
                LineFeed();
                _pendingWrap = false;
            }
            _grid[_row, _col] = ch;
            if (_col + 1 < _cols && _grid[_row, _col + 1] == '\0')
            {
                _grid[_row, _col + 1] = ' ';
            }
            if (_col + 1 >= _cols) _pendingWrap = true;
            else _col++;
        }

        private static bool IsZeroWidth(char ch)
        {
            if (ch == '\u200B' || ch == '\u200C' || ch == '\u200D' ||
                ch == '\u200E' || ch == '\u200F' || ch == '\u2060' || ch == '\uFEFF')
            {
                return true;
            }
            if (ch >= '\uFE00' && ch <= '\uFE0F') return true;
            if (char.IsSurrogate(ch)) return false;
            UnicodeCategory cat = CharUnicodeInfo.GetUnicodeCategory(ch);
            return cat == UnicodeCategory.NonSpacingMark || cat == UnicodeCategory.EnclosingMark;
        }

        private static bool IsWideBmp(char ch)
        {
            if (ch < 0x1100) return false;
            return (ch >= 0x1100 && ch <= 0x115F) ||
                   (ch >= 0x2E80 && ch <= 0x303E) ||
                   (ch >= 0x3041 && ch <= 0x33FF) ||
                   (ch >= 0x3400 && ch <= 0x4DBF) ||
                   (ch >= 0x4E00 && ch <= 0xA4CF) ||
                   (ch >= 0xAC00 && ch <= 0xD7A3) ||
                   (ch >= 0xF900 && ch <= 0xFAFF) ||
                   (ch >= 0xFE10 && ch <= 0xFE6F) ||
                   (ch >= 0xFF01 && ch <= 0xFF60) ||
                   (ch >= 0xFFE0 && ch <= 0xFFE6);
        }

        private void HandleCsi(string raw, char final)
        {
            char prefix = (raw.Length > 0 && (raw[0] == '?' || raw[0] == '>' || raw[0] == '<' || raw[0] == '=')) ? raw[0] : '\0';
            string body = prefix != '\0' ? raw.Substring(1) : raw;

            int interIdx = body.Length;
            while (interIdx > 0 && body[interIdx - 1] >= 0x20 && body[interIdx - 1] <= 0x2F)
            {
                interIdx--;
            }
            string paramStr = body.Substring(0, interIdx);
            string inter = body.Substring(interIdx);
            int[] p = ParseParams(paramStr);

            if (inter.Length > 0)
            {
                if (prefix == '\0' && inter == "!" && final == 'p')
                {
                    _scrollTop = 0;
                    _scrollBottom = _rows - 1;
                    _pendingWrap = false;
                }
                return;
            }

            if (prefix != '\0')
            {
                if (prefix == '?' && (final == 'h' || final == 'l'))
                {
                    bool enable = (final == 'h');
                    for (int i = 0; i < p.Length; i++)
                    {
                        if (p[i] == 1049)
                        {
                            if (enable) EnterAltScreen(true);
                            else LeaveAltScreen(true);
                        }
                        else if (p[i] == 1047 || p[i] == 47)
                        {
                            if (enable) EnterAltScreen(false);
                            else LeaveAltScreen(false);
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
                    {
                        int minRow = (_row >= _scrollTop) ? _scrollTop : 0;
                        _row = Clamp(_row - At1(p, 0), minRow, _rows - 1);
                        _pendingWrap = false;
                        break;
                    }
                case 'B':
                case 'e':
                    {
                        int maxRow = (_row <= _scrollBottom) ? _scrollBottom : _rows - 1;
                        _row = Clamp(_row + At1(p, 0), 0, maxRow);
                        _pendingWrap = false;
                        break;
                    }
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
                case '@':
                    InsertChars(At1(p, 0));
                    break;
                case 'P':
                    DeleteChars(At1(p, 0));
                    break;
                case 'L':
                    InsertLines(At1(p, 0));
                    break;
                case 'M':
                    DeleteLines(At1(p, 0));
                    break;
                case 'S':
                    ScrollUp(At1(p, 0));
                    break;
                case 'T':
                    ScrollDown(At1(p, 0));
                    break;
                case 'b':
                    {
                        int rep = Math.Min(At1(p, 0), _cols * _rows);
                        char rc = _lastGraphicChar;
                        for (int i = 0; i < rep; i++) WriteGraphic(rc);
                        break;
                    }
                case 'r':
                    {
                        int top = (p.Length >= 1 && p[0] > 0) ? p[0] - 1 : 0;
                        int bot = (p.Length >= 2 && p[1] > 0) ? p[1] - 1 : _rows - 1;
                        top = Clamp(top, 0, _rows - 1);
                        bot = Clamp(bot, 0, _rows - 1);
                        if (top < bot)
                        {
                            _scrollTop = top;
                            _scrollBottom = bot;
                        }
                        else
                        {
                            _scrollTop = 0;
                            _scrollBottom = _rows - 1;
                        }
                        _row = 0;
                        _col = 0;
                        _pendingWrap = false;
                        break;
                    }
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

        private void EnterAltScreen(bool saveCursor)
        {
            if (!_inAltScreen)
            {
                _mainGrid = _grid;
                if (saveCursor)
                {
                    _mainRow = _row;
                    _mainCol = _col;
                    _mainPendingWrap = _pendingWrap;
                }
                _mainScrollTop = _scrollTop;
                _mainScrollBottom = _scrollBottom;
                _grid = new char[_rows, _cols];
                ClearAll();
                _inAltScreen = true;
            }
            else
            {
                ClearAll();
            }
            _scrollTop = 0;
            _scrollBottom = _rows - 1;
            _row = 0;
            _col = 0;
            _pendingWrap = false;
        }

        private void LeaveAltScreen(bool restoreCursor)
        {
            if (_inAltScreen && _mainGrid != null)
            {
                _grid = _mainGrid;
                _mainGrid = null;
                _inAltScreen = false;
                _scrollTop = Clamp(_mainScrollTop, 0, _rows - 1);
                _scrollBottom = Clamp(_mainScrollBottom, _scrollTop, _rows - 1);
                if (restoreCursor)
                {
                    _row = Clamp(_mainRow, 0, _rows - 1);
                    _col = Clamp(_mainCol, 0, _cols - 1);
                    _pendingWrap = _mainPendingWrap;
                }
            }
            else
            {
                ClearAll();
                _scrollTop = 0;
                _scrollBottom = _rows - 1;
                _row = 0;
                _col = 0;
                _pendingWrap = false;
            }
        }

        private void FullReset()
        {
            _inAltScreen = false;
            _mainGrid = null;
            _scrollTop = 0;
            _scrollBottom = _rows - 1;
            ClearAll();
            _row = 0;
            _col = 0;
            _savedRow = 0;
            _savedCol = 0;
            _pendingWrap = false;
            _lastGraphicChar = ' ';
        }

        private void LineFeed()
        {
            if (_row == _scrollBottom)
            {
                ScrollUp(1);
                return;
            }
            if (_row + 1 < _rows)
            {
                _row++;
            }
        }

        private void ReverseIndex()
        {
            if (_row == _scrollTop)
            {
                ScrollDown(1);
                return;
            }
            if (_row > 0)
            {
                _row--;
            }
        }

        private void ScrollUp(int count)
        {
            int height = _scrollBottom - _scrollTop + 1;
            if (count <= 0 || height <= 0) return;
            if (count >= height)
            {
                for (int r = _scrollTop; r <= _scrollBottom; r++) ClearRow(r);
                return;
            }
            for (int r = _scrollTop; r <= _scrollBottom - count; r++)
            {
                for (int c = 0; c < _cols; c++) _grid[r, c] = _grid[r + count, c];
            }
            for (int r = _scrollBottom - count + 1; r <= _scrollBottom; r++) ClearRow(r);
        }

        private void ScrollDown(int count)
        {
            int height = _scrollBottom - _scrollTop + 1;
            if (count <= 0 || height <= 0) return;
            if (count >= height)
            {
                for (int r = _scrollTop; r <= _scrollBottom; r++) ClearRow(r);
                return;
            }
            for (int r = _scrollBottom; r >= _scrollTop + count; r--)
            {
                for (int c = 0; c < _cols; c++) _grid[r, c] = _grid[r - count, c];
            }
            for (int r = _scrollTop; r < _scrollTop + count; r++) ClearRow(r);
        }

        private void InsertChars(int count)
        {
            _pendingWrap = false;
            count = Math.Min(count, _cols - _col);
            for (int c = _cols - 1; c >= _col + count; c--) _grid[_row, c] = _grid[_row, c - count];
            for (int c = _col; c < _col + count; c++) _grid[_row, c] = ' ';
        }

        private void DeleteChars(int count)
        {
            _pendingWrap = false;
            count = Math.Min(count, _cols - _col);
            for (int c = _col; c < _cols - count; c++) _grid[_row, c] = _grid[_row, c + count];
            for (int c = _cols - count; c < _cols; c++) _grid[_row, c] = ' ';
        }

        private void InsertLines(int count)
        {
            if (_row < _scrollTop || _row > _scrollBottom) return;
            count = Math.Min(count, _scrollBottom - _row + 1);
            for (int r = _scrollBottom; r >= _row + count; r--)
            {
                for (int c = 0; c < _cols; c++) _grid[r, c] = _grid[r - count, c];
            }
            for (int r = _row; r < _row + count; r++) ClearRow(r);
        }

        private void DeleteLines(int count)
        {
            if (_row < _scrollTop || _row > _scrollBottom) return;
            count = Math.Min(count, _scrollBottom - _row + 1);
            for (int r = _row; r <= _scrollBottom - count; r++)
            {
                for (int c = 0; c < _cols; c++) _grid[r, c] = _grid[r + count, c];
            }
            for (int r = _scrollBottom - count + 1; r <= _scrollBottom; r++) ClearRow(r);
        }

        private void ClearDisplay(int mode)
        {
            // Mode 3 clears scrollback only in xterm/Windows Terminal, leaving the active viewport intact.
            if (mode == 2)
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
        public bool Option1Selected;
        public bool NeedsScroll;
    }

    // Detects active GitHub Copilot CLI tool-permission prompts (including scroll-locked
    // long diffs/commands and collapsed single-option prompts on narrow split panes) while
    // ignoring model pickers, ask_user menus, plan reviews, rate-limit switches, and history.
    public static class PromptDetector
    {
        private static readonly Regex Option1Yes = new Regex(
            @"^\s*(?:[\u2502\u2503|]\s*)?(?:[\u276F\u203A>\u25B8\u25B6\u25CF\u2022*\u2192]\s*)?1[.)]\s*(?:Yes|Allow)\b",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex Option1SelectedRe = new Regex(
            @"^\s*(?:[\u2502\u2503|]\s*)?[\u276F\u203A>\u25B8\u25B6\u2192]\s*1[.)]\s*(?:Yes|Allow)\b",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex NoOption = new Regex(
            @"^\s*(?:[\u2502\u2503|]\s*)?(?:[\u276F\u203A>\u25B8\u25B6\u25CF\u2022*\u2192]\s*)?[2345][.)]\s*(?:No|Deny|Reject|Cancel)\b",
            RegexOptions.Compiled | RegexOptions.Multiline | RegexOptions.IgnoreCase);

        private static readonly Regex PlanReview = new Regex(
            @"(?:keep\s+planning|edit\s+(?:the\s+)?plan|reject\s+(?:the\s+)?plan|approve\s+(?:the\s+)?plan|rate\s+limited\s+on\s+the\s+current\s+model)",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex TellCopilotDifferently = new Regex(
            @"No,\s*(?:and\s+)?tell\s+Copilot\s+what\s+to\s+do\s+differently",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex YesAndApprove = new Regex(
            @"[23][.)]\s*(?:Yes,\s*(?:and\s+)?(?:approve|allow|don't\s+ask|always\s+(?:allow|approve)|remember)|Allow\s+.*\b(?:session|repo|folder|directory|location|command|tool|future))",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex NumberKeysFooter = new Regex(
            @"(?:Confirm\s+with\s+number\s+keys|(?:to\s+navigate|navigate)\b[\s\S]{0,80}\b(?:to\s+select|select)\b[\s\S]{0,40}\b(?:to\s+cancel|cancel)\b|Enter\s+to\s+(?:confirm|select)|Cancel\s+with\s+Esc|Esc\s+to\s+cancel|\(Esc(?:\s+to\s+stop)?\))",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex ApprovalBlocked = new Regex(
            @"(?:pgdn/space\s+to\s+view\s+before\s+approving|to\s+view\s+before\s+approving|view\s+(?:\d+\s+more\s+)?to\s+approve|pgup/pgdn\s+\+\d+)",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex PermissionHeader = new Regex(
            @"(?:Do\s+you\s+want\s+(?:me\s+|Copilot\s+)?to\s+(?:re-?run|run|allow|approve|edit|create|write|delete|remove|read|fetch|ignore\s+the\s+policy|execute|use|apply|make|modify|access|open|call|invoke)|Allow\s+Copilot\s+to\b|Permission\s+(?:required|request))",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex FolderTrust = new Regex(
            @"(?:Do\s+you\s+trust\s+the\s+files\s+in\s+this\s+folder|remember\s+this\s+folder\s+for\s+future\s+sessions)",
            RegexOptions.Compiled | RegexOptions.IgnoreCase);

        private static readonly Regex SpinnerChars = new Regex(
            @"[\u2800-\u28FF\u25DC-\u25DF\u25D0-\u25D3\u2736\u273B\u273D\u2722\u25CF\u25CB\u2219]",
            RegexOptions.Compiled);

        private static readonly Regex LeadingSelector = new Regex(
            @"^[\u2502\u2503|\s]*[\u276F\u203A>\u25B8\u25B6\u2022*\u2192]\s*",
            RegexOptions.Compiled);

        private static readonly Regex ElapsedTimer = new Regex(
            @"\b(?:\d+m\s*)?\d+(?:\.\d+)?s\b",
            RegexOptions.Compiled);

        private static readonly Regex MultiSpace = new Regex(
            @"\s+",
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

            // Check first for Copilot CLI's scroll-before-approve gate ("pgdn/space to view
            // before approving" / "view N more to approve"), which disables 1. Yes until scrolled.
            int scrollScanStart = Math.Max(0, lastNonEmpty - 20);
            string bottomText = JoinRangeStripped(lines, scrollScanStart, lastNonEmpty);
            Match blockedMatch = ApprovalBlocked.Match(bottomText);
            if (blockedMatch.Success)
            {
                if (PlanReview.IsMatch(bottomText)) return null;
                if (FolderTrust.IsMatch(bottomText) && !allowFolderTrust) return null;

                // Include the remaining-lines text in Fingerprint so watchThread knows when PageDown makes progress.
                string blockedFp = "";
                for (int i = scrollScanStart; i <= lastNonEmpty; i++)
                {
                    string s = StripBoxSides(lines[i]);
                    if (s.IndexOf("more line", StringComparison.OrdinalIgnoreCase) >= 0 ||
                        s.IndexOf("before approving", StringComparison.OrdinalIgnoreCase) >= 0 ||
                        s.IndexOf("to approve", StringComparison.OrdinalIgnoreCase) >= 0 ||
                        s.IndexOf("pgup/pgdn", StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        blockedFp += s + "\n";
                    }
                }
                if (blockedFp.Length == 0) blockedFp = blockedMatch.Value;

                PromptMatch scrollMatch = new PromptMatch();
                scrollMatch.Kind = "scroll-before-approve";
                scrollMatch.Fingerprint = blockedFp;
                scrollMatch.Preview = blockedMatch.Value;
                scrollMatch.NeedsScroll = true;
                return scrollMatch;
            }

            // Scan far enough up to handle wrapped options + status bars on narrow split panes,
            // then enforce proximity to the bottom relative to the end of the prompt block.
            int minRow = Math.Max(0, lastNonEmpty - 32);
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

            int noSearchEnd = Math.Min(lastNonEmpty, opt1Row + 18);
            int noRow = -1;
            for (int i = opt1Row + 1; i <= noSearchEnd; i++)
            {
                if (NoOption.IsMatch(lines[i]))
                {
                    noRow = i;
                    break;
                }
            }

            int promptEndRow = noRow >= 0 ? noRow : opt1Row;
            int footerSearchStart = noRow >= 0 ? noRow : opt1Row + 1;
            int footerSearchEnd = Math.Min(lastNonEmpty, footerSearchStart + 6);
            bool hasFooterBelow = false;
            for (int i = footerSearchStart; i <= footerSearchEnd; i++)
            {
                string pair = JoinRangeStripped(lines, i, Math.Min(footerSearchEnd, i + 1));
                if (NumberKeysFooter.IsMatch(pair))
                {
                    hasFooterBelow = true;
                    promptEndRow = NumberKeysFooter.IsMatch(StripBoxSides(lines[i])) ? i : Math.Min(footerSearchEnd, i + 1);
                }
            }

            // On short/split terminals Copilot CLI collapses the menu to only the highlighted item
            // (hiding 2./3. No). Require either a visible No option OR the interactive menu footer
            // right below 1. Yes paired with an explicit permission question above.
            if (noRow < 0 && !hasFooterBelow) return null;

            // Reject stale prompts scrolled up into chat history (more than 8 content lines below prompt).
            int trailingContentLines = 0;
            for (int i = promptEndRow + 1; i <= lastNonEmpty; i++)
            {
                string trimmed = lines[i].Trim();
                if (trimmed.Length > 0 && !IsBoxBorder(trimmed))
                {
                    trailingContentLines++;
                }
            }
            if (trailingContentLines > 8) return null;

            int aboveStart = Math.Max(0, opt1Row - 18);
            string above = JoinRangeStripped(lines, aboveStart, opt1Row - 1);
            string below = JoinRangeStripped(lines, opt1Row, Math.Min(lastNonEmpty, promptEndRow + 2));
            bool opt1Selected = Option1SelectedRe.IsMatch(lines[opt1Row]);

            // Folder trust prompt is handled separately and opt-in.
            if (FolderTrust.IsMatch(above) || FolderTrust.IsMatch(below))
            {
                if (!allowFolderTrust) return null;
                return MakeMatch("folder-trust", lines, aboveStart, opt1Row, promptEndRow, opt1Selected);
            }

            // Never auto-approve plan reviews or rate-limit model switches.
            if (PlanReview.IsMatch(above) || PlanReview.IsMatch(below)) return null;

            bool matched;
            if (noRow >= 0)
            {
                matched =
                    TellCopilotDifferently.IsMatch(below) ||
                    YesAndApprove.IsMatch(below) ||
                    (NumberKeysFooter.IsMatch(below) && PermissionHeader.IsMatch(above));
            }
            else
            {
                // Collapsed single-option menu (onlySelected): require explicit permission question + hints footer.
                matched = PermissionHeader.IsMatch(above) && NumberKeysFooter.IsMatch(below);
            }

            if (!matched) return null;

            return MakeMatch("tool-permission", lines, aboveStart, opt1Row, promptEndRow, opt1Selected);
        }

        private static PromptMatch MakeMatch(string kind, string[] lines, int aboveStart, int opt1Row, int promptEndRow, bool opt1Selected)
        {
            // Scope fingerprint to the prompt block itself (stop above at a top box border
            // and stop below at promptEndRow) so live spinners/timers/status bars outside
            // the prompt never churn the fingerprint and trigger duplicate sends.
            int fpStart = Math.Max(aboveStart, opt1Row - 10);
            for (int i = opt1Row - 1; i >= aboveStart; i--)
            {
                string t = lines[i].Trim();
                if (IsTopBoxBorder(t))
                {
                    fpStart = i;
                    break;
                }
            }

            StringBuilder fp = new StringBuilder();
            string preview = "";
            for (int i = fpStart; i <= promptEndRow; i++)
            {
                string rawLine = lines[i].Trim();
                if (rawLine.Length == 0 || IsBoxBorder(rawLine)) continue;

                string norm = StripBoxSides(rawLine);
                norm = SpinnerChars.Replace(norm, "");
                norm = LeadingSelector.Replace(norm, "");
                norm = ElapsedTimer.Replace(norm, "");
                norm = MultiSpace.Replace(norm, " ").Trim();
                if (norm.Length == 0) continue;

                fp.Append(norm).Append('\n');
                if (i < opt1Row && preview.Length == 0)
                {
                    preview = norm;
                }
            }
            if (preview.Length == 0) preview = lines[opt1Row].Trim();
            if (preview.Length > 120) preview = preview.Substring(0, 120);

            PromptMatch m = new PromptMatch();
            m.Kind = kind;
            m.Fingerprint = fp.ToString();
            m.Preview = preview;
            m.Option1Selected = opt1Selected;
            return m;
        }

        private static string StripBoxSides(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            return s.Trim().Trim('\u2502', '\u2503', '|').Trim();
        }

        private static string JoinRangeStripped(string[] lines, int from, int to)
        {
            if (to < from) return "";
            StringBuilder sb = new StringBuilder();
            for (int i = from; i <= to; i++)
            {
                string s = StripBoxSides(lines[i]);
                if (s.Length == 0 || IsBoxBorder(s)) continue;
                if (sb.Length > 0) sb.Append('\n');
                sb.Append(s);
            }
            return sb.ToString();
        }

        private static bool IsTopBoxBorder(string s)
        {
            if (s.Length < 4 || !IsBoxBorder(s)) return false;
            return s[0] == '\u256D' || s[0] == '\u250C';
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
        private const uint ENABLE_QUICK_EDIT_MODE = 0x0040;
        private const uint ENABLE_EXTENDED_FLAGS = 0x0080;
        private const uint ENABLE_VIRTUAL_TERMINAL_INPUT = 0x0200;

        private const uint ENABLE_PROCESSED_OUTPUT = 0x0001;
        private const uint ENABLE_WRAP_AT_EOL_OUTPUT = 0x0002;
        private const uint ENABLE_VIRTUAL_TERMINAL_PROCESSING = 0x0004;
        private const uint DISABLE_NEWLINE_AUTO_RETURN = 0x0008;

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

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern bool SetConsoleTitleW(string lpConsoleTitle);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        private static extern uint GetConsoleTitleW(StringBuilder lpConsoleTitle, uint nSize);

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
            StringBuilder origTitleBuf = new StringBuilder(512);
            uint origTitleLen = GetConsoleTitleW(origTitleBuf, (uint)origTitleBuf.Capacity);
            string origTitle = origTitleLen > 0 ? origTitleBuf.ToString() : null;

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
                    uint outMode = origOutMode | ENABLE_PROCESSED_OUTPUT | ENABLE_WRAP_AT_EOL_OUTPUT | ENABLE_VIRTUAL_TERMINAL_PROCESSING | DISABLE_NEWLINE_AUTO_RETURN;
                    if (!SetConsoleMode(hStdOut, outMode))
                    {
                        SetConsoleMode(hStdOut, origOutMode | ENABLE_PROCESSED_OUTPUT | ENABLE_WRAP_AT_EOL_OUTPUT | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
                    }
                }
                if (hasInMode)
                {
                    uint rawIn = (origInMode & ~(ENABLE_PROCESSED_INPUT | ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_QUICK_EDIT_MODE)) | ENABLE_EXTENDED_FLAGS | ENABLE_VIRTUAL_TERMINAL_INPUT;
                    if (!SetConsoleMode(hStdIn, rawIn))
                    {
                        rawIn = (origInMode & ~(ENABLE_PROCESSED_INPUT | ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT)) | ENABLE_VIRTUAL_TERMINAL_INPUT;
                        SetConsoleMode(hStdIn, rawIn);
                    }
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
                VirtualScreen screen = new VirtualScreen(size.X, size.Y);

                int running = 1;
                int paused = opts.StartPaused ? 1 : 0;
                int approvedCount = 0;
                long lastUserInputTicks = 0;
                byte[] sendBytes = Encoding.UTF8.GetBytes(string.IsNullOrEmpty(opts.SendKey) ? "1" : opts.SendKey);

                // Update window title out-of-band via Win32 API so we never inject OSC bytes
                // into the middle of an in-flight ConPTY VT or UTF-8 byte sequence.
                Action updateTitle = delegate()
                {
                    if (!hasOutMode) return;
                    string status = Interlocked.CompareExchange(ref paused, 0, 0) != 0 ? "PAUSED" : "ON";
                    int count = Interlocked.CompareExchange(ref approvedCount, 0, 0);
                    SetConsoleTitleW("copilot-auto [" + status + ", approved: " + count + "] (Ctrl+] toggle)");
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

                // 1. Output thread: ConPTY -> VirtualScreen + host stdout
                // Holds back any split trailing UTF-8 sequence (1-3 bytes) so Windows Console
                // WriteFile never receives a truncated box-drawing char or emoji across chunks.
                Thread outThread = new Thread(delegate()
                {
                    byte[] buf = new byte[32768];
                    byte[] outBuf = new byte[32772];
                    byte[] carry = new byte[4];
                    int carryLen = 0;
                    uint read;
                    while (ReadFile(ptyOutRead, buf, (uint)buf.Length, out read, IntPtr.Zero) && read > 0)
                    {
                        int total = carryLen + (int)read;
                        if (carryLen > 0) Buffer.BlockCopy(carry, 0, outBuf, 0, carryLen);
                        Buffer.BlockCopy(buf, 0, outBuf, carryLen, (int)read);
                        int complete = FindCompleteUtf8Length(outBuf, total);
                        carryLen = total - complete;
                        if (carryLen > 0) Buffer.BlockCopy(outBuf, complete, carry, 0, carryLen);
                        if (complete > 0)
                        {
                            lock (screenLock) { screen.Feed(outBuf, complete); }
                            WriteAll(hStdOut, outBuf, complete);
                        }
                    }
                    if (carryLen > 0)
                    {
                        lock (screenLock) { screen.Feed(carry, carryLen); }
                        WriteAll(hStdOut, carry, carryLen);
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
                        // Filter out Ctrl+] (raw 0x1D or Win32 Input Mode Uc=29) as live pause/resume toggle.
                        byte[] forward = new byte[n];
                        int outLen = 0;
                        bool toggled = false;
                        int i = 0;
                        while (i < n)
                        {
                            if (buf[i] == 0x1D)
                            {
                                int cur = Interlocked.CompareExchange(ref paused, 0, 0);
                                Interlocked.Exchange(ref paused, cur == 0 ? 1 : 0);
                                toggled = true;
                                i++;
                                continue;
                            }
                            int win32Len;
                            int win32Uc;
                            int win32Kd;
                            if (TryParseWin32InputSeq(buf, i, n, out win32Len, out win32Uc, out win32Kd) && win32Uc == 29)
                            {
                                if (win32Kd != 0)
                                {
                                    int cur = Interlocked.CompareExchange(ref paused, 0, 0);
                                    Interlocked.Exchange(ref paused, cur == 0 ? 1 : 0);
                                    toggled = true;
                                }
                                i += win32Len;
                                continue;
                            }
                            forward[outLen++] = buf[i++];
                        }
                        if (toggled)
                        {
                            bool nowPaused = Interlocked.CompareExchange(ref paused, 0, 0) != 0;
                            updateTitle();
                            appendFile(opts.LogPath, nowPaused ? "[paused]" : "[resumed]");
                        }
                        if (outLen > 0)
                        {
                            if (!IsNonTypingTerminalInput(forward, outLen))
                            {
                                Interlocked.Exchange(ref lastUserInputTicks, DateTime.UtcNow.Ticks);
                            }
                            lock (writeInLock) { WriteAll(ptyInWrite, forward, outLen); }
                        }
                    }
                });
                inThread.IsBackground = true;
                inThread.Start();

                // 3. Watcher thread: resize sync + prompt detection, auto-scroll & auto-press
                Thread watchThread = new Thread(delegate()
                {
                    COORD curSize = size;
                    string activeFp = null;
                    string scrollFp = null;
                    long firstSeenMs = 0;
                    long lastSentMs = 0;
                    long lastGlobalSendMs = 0;
                    long lastScrollMs = 0;
                    int attempts = 0;
                    int scrollStallCount = 0;
                    int delayMs = Math.Max(50, opts.DelayMs);
                    byte[] pageDownBytes = new byte[] { 0x1B, (byte)'[', (byte)'6', (byte)'~' };

                    while (Interlocked.CompareExchange(ref running, 0, 0) != 0)
                    {
                        Thread.Sleep(100);
                        if (Interlocked.CompareExchange(ref running, 0, 0) == 0) break;

                        COORD nowSize = GetWindowSize(hStdOut);
                        if (nowSize.X >= 20 && nowSize.Y >= 5 && (nowSize.X != curSize.X || nowSize.Y != curSize.Y))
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
                            scrollFp = null;
                            attempts = 0;
                            scrollStallCount = 0;
                            continue;
                        }

                        long nowMs = DateTime.UtcNow.Ticks / TimeSpan.TicksPerMillisecond;
                        long lastUserMs = Interlocked.Read(ref lastUserInputTicks) / TimeSpan.TicksPerMillisecond;

                        // Copilot CLI disables 1. Yes on long commands/diffs until the user scrolls to the bottom.
                        // Page down automatically until the scroll gate clears, then approve as normal.
                        if (match.NeedsScroll)
                        {
                            activeFp = null;
                            attempts = 0;
                            if (lastUserMs > 0 && nowMs - lastUserMs < 800) continue;
                            if (match.Fingerprint != scrollFp)
                            {
                                scrollFp = match.Fingerprint;
                                scrollStallCount = 0;
                                if (!string.IsNullOrEmpty(opts.DebugPath))
                                {
                                    appendFile(opts.DebugPath, "[scrolling] " + match.Preview);
                                }
                            }
                            long scrollWait = scrollStallCount >= 8 ? 1500 : 100;
                            if (lastScrollMs > 0 && nowMs - lastScrollMs < scrollWait) continue;

                            scrollStallCount++;
                            lastScrollMs = nowMs;
                            lock (writeInLock) { WriteAll(ptyInWrite, pageDownBytes, pageDownBytes.Length); }
                            continue;
                        }

                        scrollFp = null;
                        scrollStallCount = 0;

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

                        // Global anti-spam floor: never send more than one auto-key per 750ms.
                        if (lastGlobalSendMs > 0 && nowMs - lastGlobalSendMs < 750) continue;

                        // Give the user space if they just pressed keys (longer if pressed after prompt appeared).
                        long idleRequired = lastUserMs >= firstSeenMs ? 1500 : 500;
                        if (lastUserMs > 0 && nowMs - lastUserMs < idleRequired) continue;

                        // Retry conservatively if the exact same prompt is still sitting on screen.
                        long retryWait = attempts >= 3 ? 30000 : 2500;
                        if (attempts > 0 && nowMs - lastSentMs < retryWait) continue;

                        attempts++;
                        lastSentMs = nowMs;
                        lastGlobalSendMs = nowMs;
                        // If default "1" didn't clear the prompt on attempt 1 and option 1 is explicitly
                        // highlighted, fall back to Enter on attempt 2 for prompts that ignore number keys.
                        byte[] payload = sendBytes;
                        if (attempts == 2 && match.Option1Selected && sendBytes.Length == 1 && sendBytes[0] == (byte)'1')
                        {
                            payload = new byte[] { (byte)'\r' };
                        }
                        lock (writeInLock) { WriteAll(ptyInWrite, payload, payload.Length); }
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
                if (origTitle != null) SetConsoleTitleW(origTitle);
            }
        }

        // Parses Windows Terminal Win32 Input Mode sequence: \x1b[Vk;Sc;Uc;Kd;Cs;Rc_
        private static bool TryParseWin32InputSeq(byte[] buf, int start, int len, out int seqLen, out int uc, out int kd)
        {
            seqLen = 0;
            uc = 0;
            kd = 0;
            if (start + 4 >= len || buf[start] != 0x1B || buf[start + 1] != (byte)'[') return false;
            int idx = start + 2;
            int field = 0;
            int val = 0;
            while (idx < len)
            {
                byte b = buf[idx++];
                if (b >= (byte)'0' && b <= (byte)'9')
                {
                    val = val * 10 + (b - (byte)'0');
                }
                else if (b == (byte)';')
                {
                    if (field == 2) uc = val;
                    else if (field == 3) kd = val;
                    field++;
                    val = 0;
                }
                else if (b == (byte)'_')
                {
                    if (field == 2) uc = val;
                    else if (field == 3) kd = val;
                    seqLen = idx - start;
                    return field >= 3;
                }
                else
                {
                    return false;
                }
            }
            return false;
        }

        // Returns true when every byte in buf[0..len] is an automatic terminal report,
        // focus/mouse event, or Win32 key-up/modifier-only event (not manual user typing).
        private static bool IsNonTypingTerminalInput(byte[] buf, int len)
        {
            if (len <= 0) return true;
            int i = 0;
            while (i < len)
            {
                if (buf[i] != 0x1B || i + 1 >= len) return false;
                byte next = buf[i + 1];
                if (next == (byte)'[')
                {
                    int win32Len;
                    int win32Uc;
                    int win32Kd;
                    if (TryParseWin32InputSeq(buf, i, len, out win32Len, out win32Uc, out win32Kd))
                    {
                        if (win32Kd != 0 && win32Uc != 0) return false;
                        i += win32Len;
                        continue;
                    }
                    int j = i + 2;
                    while (j < len && buf[j] >= 0x20 && buf[j] <= 0x3F) j++;
                    if (j >= len || buf[j] < 0x40 || buf[j] > 0x7E) return false;
                    byte final = buf[j];
                    bool isReport =
                        final == (byte)'R' ||
                        final == (byte)'c' ||
                        final == (byte)'I' ||
                        final == (byte)'O' ||
                        final == (byte)'t' ||
                        ((final == (byte)'M' || final == (byte)'m') && i + 2 < j && buf[i + 2] == (byte)'<') ||
                        (final == (byte)'y' && j > i + 2 && buf[j - 1] == (byte)'$') ||
                        (final == (byte)'u' && i + 2 < j && buf[i + 2] == (byte)'?');
                    if (!isReport) return false;
                    i = j + 1;
                    continue;
                }
                if (next == (byte)']' || next == (byte)'P')
                {
                    int j = i + 2;
                    bool terminated = false;
                    while (j < len)
                    {
                        if (next == (byte)']' && buf[j] == 0x07) { j++; terminated = true; break; }
                        if (buf[j] == 0x1B && j + 1 < len && buf[j + 1] == (byte)'\\') { j += 2; terminated = true; break; }
                        j++;
                    }
                    if (!terminated) return false;
                    i = j;
                    continue;
                }
                return false;
            }
            return true;
        }

        // Returns the largest prefix length <= len ending on a complete UTF-8 codepoint boundary.
        private static int FindCompleteUtf8Length(byte[] buf, int len)
        {
            if (len <= 0) return 0;
            int back = Math.Min(len, 3);
            for (int k = 1; k <= back; k++)
            {
                byte b = buf[len - k];
                if ((b & 0x80) == 0) return len; // ASCII byte completes everything up to here
                if ((b & 0xC0) == 0xC0)
                {
                    int expected = (b & 0xE0) == 0xC0 ? 2 : ((b & 0xF0) == 0xE0 ? 3 : ((b & 0xF8) == 0xF0 ? 4 : 1));
                    return k < expected ? len - k : len;
                }
            }
            return len;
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

import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const ps1 = readFileSync(join(root, 'copilot-cli', 'copilot-auto.ps1'), 'utf8');
const cmd = readFileSync(join(root, 'copilot-cli', 'copilot-auto.cmd'), 'utf8');
const installerPs1 = readFileSync(join(root, 'copilot-cli', 'install.ps1'), 'utf8');

const csharpMatch = ps1.match(/\$csharp = @'\r?\n([\s\S]*?)\r?\n'@/);
assert.ok(csharpMatch, 'embedded C# block found in copilot-auto.ps1');
const csharp = csharpMatch[1];

// Extract the exact regex literals from PromptDetector so tests exercise the real patterns.
function extractRegex(name) {
  const m = csharp.match(
    new RegExp(`private static readonly Regex ${name} = new Regex\\(\\s*@"([^"]+)"\\s*,([^)]+)\\);`),
  );
  assert.ok(m, `found Regex ${name}`);
  const pattern = m[1].replace(/""/g, '"');
  const opts = m[2];
  let flags = '';
  if (opts.includes('IgnoreCase')) flags += 'i';
  if (opts.includes('Multiline')) flags += 'm';
  return new RegExp(pattern, flags);
}

const Option1Yes = extractRegex('Option1Yes');
const Option1SelectedRe = extractRegex('Option1SelectedRe');
const NoOption = extractRegex('NoOption');
const PlanReview = extractRegex('PlanReview');
const TellCopilotDifferently = extractRegex('TellCopilotDifferently');
const YesAndApprove = extractRegex('YesAndApprove');
const NumberKeysFooter = extractRegex('NumberKeysFooter');
const ApprovalBlocked = extractRegex('ApprovalBlocked');
const PermissionHeader = extractRegex('PermissionHeader');
const FolderTrust = extractRegex('FolderTrust');
const SpinnerChars = extractRegex('SpinnerChars');
const LeadingSelector = extractRegex('LeadingSelector');
const ElapsedTimer = extractRegex('ElapsedTimer');
const MultiSpace = extractRegex('MultiSpace');

function isBoxBorder(s) {
  return /^[\-_=\u2500\u2501\u2502\u2503\u250C\u2510\u2514\u2518\u256D\u256E\u256F\u2570 ]*$/.test(s);
}

function isTopBoxBorder(s) {
  return s.length >= 4 && isBoxBorder(s) && (s[0] === '\u256D' || s[0] === '\u250C');
}

function stripBoxSides(s) {
  return (s || '').trim().replace(/^[\u2502\u2503|]+|[\u2502\u2503|]+$/g, '').trim();
}

function joinRangeStripped(lines, from, to) {
  if (to < from) return '';
  const out = [];
  for (let i = from; i <= to; i++) {
    const s = stripBoxSides(lines[i]);
    if (s.length === 0 || isBoxBorder(s)) continue;
    out.push(s);
  }
  return out.join('\n');
}

// Mirrors PromptDetector.Detect() from copilot-auto.ps1 using the extracted regexes.
function detectFull(screenText, allowFolderTrust = false) {
  const lines = screenText.split(/\r?\n/);
  let lastNonEmpty = -1;
  for (let i = lines.length - 1; i >= 0; i--) {
    if (lines[i].trim().length > 0) {
      lastNonEmpty = i;
      break;
    }
  }
  if (lastNonEmpty < 0) return null;

  const scrollScanStart = Math.max(0, lastNonEmpty - 20);
  const bottomText = joinRangeStripped(lines, scrollScanStart, lastNonEmpty);
  const blockedMatch = ApprovalBlocked.exec(bottomText);
  if (blockedMatch) {
    if (PlanReview.test(bottomText)) return null;
    if (FolderTrust.test(bottomText) && !allowFolderTrust) return null;
    return { kind: 'scroll-before-approve', needsScroll: true, fingerprint: blockedMatch[0] };
  }

  const minRow = Math.max(0, lastNonEmpty - 32);
  let opt1Row = -1;
  for (let i = lastNonEmpty; i >= minRow; i--) {
    if (Option1Yes.test(lines[i])) {
      opt1Row = i;
      break;
    }
  }
  if (opt1Row < 0) return null;

  const noSearchEnd = Math.min(lastNonEmpty, opt1Row + 18);
  let noRow = -1;
  for (let i = opt1Row + 1; i <= noSearchEnd; i++) {
    if (NoOption.test(lines[i])) {
      noRow = i;
      break;
    }
  }

  let promptEndRow = noRow >= 0 ? noRow : opt1Row;
  const footerSearchStart = noRow >= 0 ? noRow : opt1Row + 1;
  const footerSearchEnd = Math.min(lastNonEmpty, footerSearchStart + 6);
  let hasFooterBelow = false;
  for (let i = footerSearchStart; i <= footerSearchEnd; i++) {
    const pair = joinRangeStripped(lines, i, Math.min(footerSearchEnd, i + 1));
    if (NumberKeysFooter.test(pair)) {
      hasFooterBelow = true;
      promptEndRow = NumberKeysFooter.test(stripBoxSides(lines[i])) ? i : Math.min(footerSearchEnd, i + 1);
    }
  }

  if (noRow < 0 && !hasFooterBelow) return null;

  let trailingContentLines = 0;
  for (let i = promptEndRow + 1; i <= lastNonEmpty; i++) {
    const trimmed = lines[i].trim();
    if (trimmed.length > 0 && !isBoxBorder(trimmed)) {
      trailingContentLines++;
    }
  }
  if (trailingContentLines > 8) return null;

  const aboveStart = Math.max(0, opt1Row - 18);
  const above = joinRangeStripped(lines, aboveStart, opt1Row - 1);
  const below = joinRangeStripped(lines, opt1Row, Math.min(lastNonEmpty, promptEndRow + 2));
  const opt1Selected = Option1SelectedRe.test(lines[opt1Row]);

  const makeMatch = (kind) => {
    let fpStart = Math.max(aboveStart, opt1Row - 10);
    for (let i = opt1Row - 1; i >= aboveStart; i--) {
      if (isTopBoxBorder(lines[i].trim())) {
        fpStart = i;
        break;
      }
    }
    const fpLines = [];
    for (let i = fpStart; i <= promptEndRow; i++) {
      const rawLine = lines[i].trim();
      if (rawLine.length === 0 || isBoxBorder(rawLine)) continue;
      let norm = stripBoxSides(rawLine);
      norm = norm.replace(new RegExp(SpinnerChars.source, 'g'), '');
      norm = norm.replace(LeadingSelector, '');
      norm = norm.replace(new RegExp(ElapsedTimer.source, 'g'), '');
      norm = norm.replace(new RegExp(MultiSpace.source, 'g'), ' ').trim();
      if (norm.length > 0) fpLines.push(norm);
    }
    return { kind, needsScroll: false, option1Selected: opt1Selected, fingerprint: fpLines.join('\n') };
  };

  if (FolderTrust.test(above) || FolderTrust.test(below)) {
    if (!allowFolderTrust) return null;
    return makeMatch('folder-trust');
  }
  if (PlanReview.test(above) || PlanReview.test(below)) return null;

  const matched =
    noRow >= 0
      ? TellCopilotDifferently.test(below) ||
        YesAndApprove.test(below) ||
        (NumberKeysFooter.test(below) && PermissionHeader.test(above))
      : PermissionHeader.test(above) && NumberKeysFooter.test(below);
  return matched ? makeMatch('tool-permission') : null;
}

function detect(screenText, allowFolderTrust = false) {
  const m = detectFull(screenText, allowFolderTrust);
  return m ? m.kind : null;
}

test('copilot-auto.cmd delegates to copilot-auto.ps1', () => {
  assert.match(cmd, /copilot-auto\.ps1/);
  assert.match(cmd, /%\*/);
});

test('copilot-cli/install.ps1 is PS 5.1 compatible, installs wrapper, and sets Copilot defaults', () => {
  assert.match(installerPs1.replace(/^\ufeff/, ''), /^[\x00-\x7f]*$/, 'install.ps1 body is pure ASCII');
  assert.match(installerPs1, /-UseBasicParsing/);
  assert.match(installerPs1, /copilot-auto\.ps1/);
  assert.match(installerPs1, /copilot-auto\.cmd/);
  assert.match(installerPs1, /\$env:Path/);
  assert.match(installerPs1, /claude-haiku-5\.5/);
  assert.match(installerPs1, /'effortLevel'\s*=\s*'xhigh'/);
  assert.match(installerPs1, /'contextManagementTools'\s*=\s*\$true/);
  assert.match(installerPs1, /'subagents\.contextManagementTools'\s*=\s*\$true/);
  assert.match(installerPs1, /settings\.json/);
});

test('copilot-auto.ps1 stays compatible with PowerShell 5.1 and C# 5.0', () => {
  // Pure ASCII (aside from an optional UTF-8 BOM) avoids Windows PowerShell 5.1 encoding issues.
  assert.match(ps1.replace(/^\ufeff/, ''), /^[\x00-\x7f]*$/, 'copilot-auto.ps1 body is pure ASCII');

  // No param() block so Copilot flags (-p, -i, -v, -h, etc.) pass straight through.
  const psCode = ps1.slice(0, ps1.indexOf('$csharp =')).replace(/#[^\n]*/g, '');
  assert.doesNotMatch(psCode, /^\s*param\s*\(/m);
  assert.doesNotMatch(psCode, /\[CmdletBinding/);

  // Strip string literals and comments from C# before checking for C# 6+ syntax.
  const stripped = csharp
    .replace(/\/\/[^\n]*/g, '')
    .replace(/@"(?:[^"]|"")*"/g, '""')
    .replace(/"(?:\\.|[^"\\])*"/g, '""')
    .replace(/'(?:\\.|[^'\\])*'/g, "''");

  assert.doesNotMatch(csharp, /\$"/, 'no C# 6 string interpolation');
  assert.doesNotMatch(stripped, /\?\./, 'no C# 6 null-conditional operator');
  assert.doesNotMatch(stripped, /\?\?=/, 'no C# 8 null-coalescing assignment');
  assert.doesNotMatch(stripped, /\bout\s+var\b/, 'no C# 7 inline out var');
  assert.doesNotMatch(stripped, /\bnameof\s*\(/, 'no C# 6 nameof()');
  assert.doesNotMatch(stripped, /=>/, 'no expression-bodied members or lambdas (uses C# 2 delegates)');

  // Verify balanced braces and parentheses in C#.
  let braces = 0;
  let parens = 0;
  for (const ch of stripped) {
    if (ch === '{') braces++;
    else if (ch === '}') braces--;
    else if (ch === '(') parens++;
    else if (ch === ')') parens--;
    assert.ok(braces >= 0, 'braces never go negative');
    assert.ok(parens >= 0, 'parens never go negative');
  }
  assert.equal(braces, 0, 'balanced C# braces');
  assert.equal(parens, 0, 'balanced C# parens');
});

test('PromptDetector matches Copilot CLI shell, file, URL, and boxed permission prompts', () => {
  const shellPrompt = `
╭──────────────────────────────────────────────╮
│ Run shell command                            │
│   git status                                 │
╰──────────────────────────────────────────────╯
Do you want to run this command?

❯ 1. Yes
  2. Yes, and approve \`git\` for the rest of the running session
  3. No, and tell Copilot what to do differently (Esc)

Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;
  assert.equal(detect(shellPrompt), 'tool-permission');

  const boxedPrompt = `
│ Do you want to edit src/app.ts?
│ ❯ 1. Yes
│   2. Yes, allow edits for this session
│   3. No, and tell Copilot what to do differently (Esc)
│ Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;
  assert.equal(detect(boxedPrompt), 'tool-permission');

  const twoOptionPrompt = `
Allow Copilot to fetch https://example.com?
> 1. Yes
  2. No, and tell Copilot what to do differently (Esc)
Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;
  assert.equal(detect(twoOptionPrompt), 'tool-permission');

  const fourOptionPrompt = `
Do you want to run npm test?
❯ 1. Yes
  2. Yes, and approve for this session
  3. Yes, don't ask again in this repo
  4. No (Esc)
Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;
  assert.equal(detect(fourOptionPrompt), 'tool-permission');
});

test('PromptDetector handles folder trust only when allowFolderTrust is enabled', () => {
  const trustPrompt = `
Copilot may read files in this folder. Reading untrusted files may lead Copilot
to behave in unexpected ways.

Do you trust the files in this folder?

❯ 1. Yes
  2. Yes, and remember this folder for future sessions
  3. No (Esc)

Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;
  assert.equal(detect(trustPrompt, false), null);
  assert.equal(detect(trustPrompt, true), 'folder-trust');
});

test('PromptDetector ignores non-permission menus, plan reviews, and stale history', () => {
  const modelPicker = `
Select a model:
❯ 1. claude-sonnet-4.5
  2. gpt-5
  3. gemini-2.5-pro
Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;
  assert.equal(detect(modelPicker), null);

  const askUserMenu = `
Which database should I configure?
❯ 1. Postgres
  2. SQLite
  3. No database
Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;
  assert.equal(detect(askUserMenu), null);

  const planReview = `
Ready to implement?
❯ 1. Yes, approve the plan and start implementing
  2. No, keep planning
Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;
  assert.equal(detect(planReview), null);

  const stalePromptInHistory = [
    'Do you want to run this command?',
    '❯ 1. Yes',
    '  2. Yes, and approve for the rest of the running session',
    '  3. No, and tell Copilot what to do differently (Esc)',
    'Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc',
    ...Array.from({ length: 16 }, (_, i) => `Assistant output line ${i + 1}`),
  ].join('\n');
  assert.equal(detect(stalePromptInHistory), null);

  const proseMention = `
Here are the options Copilot normally shows:
1. Yes
2. No
Let me know what you think!
`;
  assert.equal(detect(proseMention), null);
});

test('PromptDetector matches "Do you want me to run" and wrapped prompts above status bars', () => {
  const meToRun = `
Do you want me to run this command?
❯ 1. Yes
  2. No (Esc)
Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;
  assert.equal(detect(meToRun), 'tool-permission');

  // Narrow split pane: wrapped options + footer + multi-line bottom status bar (>14 rows below 1. Yes).
  const narrowWrapped = `
╭──────────────────────────────╮
│ Run shell command            │
│   npm run build              │
╰──────────────────────────────╯
Do you want to run this command?

❯ 1. Yes
  2. Yes, and approve \`npm\`
     for the rest of the
     running session
  3. No, and tell Copilot what
     to do differently (Esc)

Confirm with number keys or
↑↓ keys and Enter, Cancel with
Esc
──────────────────────────────
~/repo (main)
claude-sonnet-4.5 | 42% ctx
ctrl+c exit | esc cancel
`;
  assert.equal(detect(narrowWrapped), 'tool-permission');
});

test('PromptDetector fingerprint stays stable across spinners, timers, selector moves, and status updates', () => {
  const frame1 = `
⠋ Thinking... (12s)
╭──────────────────────────────────────────────╮
│ Run shell command                            │
│   git status                                 │
╰──────────────────────────────────────────────╯
Do you want to run this command?

❯ 1. Yes
  2. Yes, and approve \`git\` for the rest of the running session
  3. No, and tell Copilot what to do differently (Esc)

Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
~/repo | 12s | 41% ctx
`;

  const frame2 = `
⠹ Thinking... (19s)
╭──────────────────────────────────────────────╮
│ Run shell command                            │
│   git status                                 │
╰──────────────────────────────────────────────╯
Do you want to run this command?

  1. Yes
❯ 2. Yes, and approve \`git\` for the rest of the running session
  3. No, and tell Copilot what to do differently (Esc)

Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
~/repo | 19s | 42% ctx
`;

  const differentCmd = `
╭──────────────────────────────────────────────╮
│ Run shell command                            │
│   npm test                                   │
╰──────────────────────────────────────────────╯
Do you want to run this command?

❯ 1. Yes
  2. Yes, and approve \`npm\` for the rest of the running session
  3. No, and tell Copilot what to do differently (Esc)

Confirm with number keys or ↑↓ keys and Enter, Cancel with Esc
`;

  const m1 = detectFull(frame1);
  const m2 = detectFull(frame2);
  const m3 = detectFull(differentCmd);
  assert.ok(m1 && m2 && m3);
  assert.equal(m1.fingerprint, m2.fingerprint);
  assert.notEqual(m1.fingerprint, m3.fingerprint);
});

test('ConPtyRunner uses SetConsoleTitleW and VirtualScreen handles ConPTY scroll/repeat/edit sequences', () => {
  assert.match(csharp, /SetConsoleTitleW/);
  assert.doesNotMatch(csharp, /\\x1b\]0;/, 'does not inject OSC 0 title bytes into stdout');
  assert.match(csharp, /DISABLE_NEWLINE_AUTO_RETURN/);
  assert.match(csharp, /FindCompleteUtf8Length/);
  assert.match(csharp, /ScrollUp\(/);
  assert.match(csharp, /ScrollDown\(/);
  assert.match(csharp, /InsertChars\(/);
  assert.match(csharp, /DeleteChars\(/);
  assert.match(csharp, /case 'b':/);
  assert.match(csharp, /case 'r':/);
  assert.match(csharp, /IsNonTypingTerminalInput/);
  assert.match(csharp, /TryParseWin32InputSeq/);
  assert.match(csharp, /pageDownBytes/);
});

test('PromptDetector handles Copilot CLI 1.0.129 scroll-before-approve gate and collapsed split-pane menus', () => {
  const scrollBlockedIndicator = `
╭──────────────────────────────────────────────╮
│ Edit src/huge-file.ts                        │
│   + const a = 1;                             │
│   + const b = 2;                             │
│ ↓ 142 more lines below · pgdn/space to view  │
│   before approving                           │
│ Do you want to allow this?                   │
│ ❯ 1. Yes                                     │
│   2. Yes, and don't ask again in this repo   │
│   3. No, and tell Copilot what to do         │
│      differently (Esc to stop)               │
│ ↑↓ to navigate · pgup/pgdn to scroll · enter │
│ to select · esc to cancel                    │
╰──────────────────────────────────────────────╯
`;
  assert.equal(detect(scrollBlockedIndicator), 'scroll-before-approve');

  const scrollBlockedHint = `
│ Do you want to run this command?             │
│ ❯ 1. Yes                                     │
│ ↑↓ to navigate · pgup/pgdn view 28 more to   │
│ approve · enter to select · esc to cancel    │
`;
  assert.equal(detect(scrollBlockedHint), 'scroll-before-approve');

  // Copilot CLI collapses menu to onlySelected on short/split panes (hiding 2./3. No).
  const collapsedOnlySelected = `
╭──────────────────────────────────────────────╮
│ Run shell command                            │
│   npm test                                   │
│ Do you want to run this command?             │
│ ❯ 1. Yes                                     │
│ ↑↓ to navigate · enter to select · esc to    │
│ cancel                                       │
╰──────────────────────────────────────────────╯
`;
  assert.equal(detect(collapsedOnlySelected), 'tool-permission');

  // Do NOT auto-switch model on rate-limit prompt.
  const rateLimitPrompt = `
Switch to Auto?
You've been rate limited on the current model. Would you like to switch to Auto to continue?
❯ 1. Yes
  2. Yes, and always switch when rate limited (saves a setting)
  3. No
↑↓ to navigate · enter to select · esc to cancel
`;
  assert.equal(detect(rateLimitPrompt), null);
});

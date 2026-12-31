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
const NoOption = extractRegex('NoOption');
const PlanReview = extractRegex('PlanReview');
const TellCopilotDifferently = extractRegex('TellCopilotDifferently');
const YesAndApprove = extractRegex('YesAndApprove');
const NumberKeysFooter = extractRegex('NumberKeysFooter');
const PermissionHeader = extractRegex('PermissionHeader');
const FolderTrust = extractRegex('FolderTrust');

// Mirrors PromptDetector.Detect() from copilot-auto.ps1 using the extracted regexes.
function detect(screenText, allowFolderTrust = false) {
  const lines = screenText.split(/\r?\n/);
  let lastNonEmpty = -1;
  for (let i = lines.length - 1; i >= 0; i--) {
    if (lines[i].trim().length > 0) {
      lastNonEmpty = i;
      break;
    }
  }
  if (lastNonEmpty < 0) return null;

  const minRow = Math.max(0, lastNonEmpty - 14);
  let opt1Row = -1;
  for (let i = lastNonEmpty; i >= minRow; i--) {
    if (Option1Yes.test(lines[i])) {
      opt1Row = i;
      break;
    }
  }
  if (opt1Row < 0) return null;

  const aboveStart = Math.max(0, opt1Row - 10);
  const above = lines.slice(aboveStart, opt1Row).join('\n');
  const below = lines.slice(opt1Row, lastNonEmpty + 1).join('\n');

  if (FolderTrust.test(above) || FolderTrust.test(below)) {
    if (!allowFolderTrust || !NoOption.test(below)) return null;
    return 'folder-trust';
  }
  if (PlanReview.test(above) || PlanReview.test(below)) return null;
  if (!NoOption.test(below)) return null;

  const matched =
    TellCopilotDifferently.test(below) ||
    YesAndApprove.test(below) ||
    (NumberKeysFooter.test(below) && PermissionHeader.test(above));
  return matched ? 'tool-permission' : null;
}

test('copilot-auto.cmd delegates to copilot-auto.ps1', () => {
  assert.match(cmd, /copilot-auto\.ps1/);
  assert.match(cmd, /%\*/);
});

test('copilot-cli/install.ps1 is PS 5.1 compatible and installs both wrapper files', () => {
  assert.match(installerPs1.replace(/^\ufeff/, ''), /^[\x00-\x7f]*$/, 'install.ps1 body is pure ASCII');
  assert.match(installerPs1, /-UseBasicParsing/);
  assert.match(installerPs1, /copilot-auto\.ps1/);
  assert.match(installerPs1, /copilot-auto\.cmd/);
  assert.match(installerPs1, /\$env:Path/);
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

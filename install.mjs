// Turns on auto-approval in VS Code and VS Code Insiders, for the current user.
// Works on Linux, macOS and Windows.
//
//   node install.mjs              install (safe to run again)
//   node install.mjs --check      show what is and is not set, change nothing
//   node install.mjs --uninstall  remove the settings again
//
// It edits the user settings of every VS Code and Insiders profile, and backs up
// each file before its first change. Organization policies still win; --check
// lists the ones Windows has for VS Code.
import { execFileSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

// Reads the top level of a settings.json, which may hold comments and trailing
// commas. Returns where each property sits, so edits leave the rest untouched.
export function parseTop(text) {
  let i = text.charCodeAt(0) === 0xfeff ? 1 : 0;
  const fail = (what) => {
    throw new Error(what + ' at offset ' + i);
  };
  const skip = () => {
    for (;;) {
      if (/\s/.test(text[i] ?? '')) i++;
      else if (text.startsWith('//', i)) {
        while (i < text.length && text[i] !== '\n') i++;
      } else if (text.startsWith('/*', i)) {
        const end = text.indexOf('*/', i + 2);
        if (end < 0) fail('unclosed comment');
        i = end + 2;
      } else return;
    }
  };
  const string = () => {
    const start = i++;
    while (text[i] !== '"') {
      if (i >= text.length || text[i] === '\n') fail('unclosed string');
      i += text[i] === '\\' ? 2 : 1;
    }
    i++;
    return JSON.parse(text.slice(start, i));
  };
  const value = () => {
    skip();
    if (text[i] === '"') return string();
    if (text[i] === '{') return object().value;
    if (text[i] === '[') {
      const list = [];
      i++;
      for (;;) {
        skip();
        if (text[i] === ']') return i++, list;
        list.push(value());
        skip();
        if (text[i] === ',') i++;
        else if (text[i] !== ']') fail('expected , or ]');
      }
    }
    const word = /^[-+\w.]+/.exec(text.slice(i, i + 64))?.[0];
    if (!word) fail('expected a value');
    const parsed = JSON.parse(word);
    i += word.length;
    return parsed;
  };
  const object = () => {
    if (text[i] !== '{') fail('expected {');
    const open = i++;
    const props = [];
    const result = {};
    for (;;) {
      skip();
      if (text[i] === '}') return { open, close: i++, props, value: result };
      if (text[i] !== '"') fail('expected a property name');
      const start = i;
      const key = string();
      skip();
      if (text[i] !== ':') fail('expected :');
      i++;
      skip();
      const valueStart = i;
      const parsed = value();
      const prop = { key, start, valueStart, end: i, comma: -1 };
      Object.defineProperty(result, key, { value: parsed, enumerable: true, configurable: true, writable: true });
      props.push(prop);
      skip();
      if (text[i] === ',') prop.comma = i++;
      else if (text[i] !== '}') fail('expected , or }');
    }
  };
  skip();
  const top = object();
  skip();
  if (i < text.length) fail('unexpected text after the settings');
  return top;
}

export function setKey(text, key, value) {
  if (!text.trim()) text = '{\n}\n';
  const top = parseTop(text);
  const json = JSON.stringify(value);
  // With duplicate keys the last one counts.
  const prop = top.props.findLast((p) => p.key === key);
  if (prop) return text.slice(0, prop.valueStart) + json + text.slice(prop.end);
  const eol = text.includes('\r\n') ? '\r\n' : '\n';
  const indent = /\n([ \t]+)"/.exec(text)?.[1] ?? '    ';
  const line = eol + indent + JSON.stringify(key) + ': ' + json;
  // Added first, so a comment after the last property cannot get in the way.
  const rest = text.slice(top.open + 1);
  const after = top.props.length ? ',' : /^[ \t]*\r?\n/.test(rest) ? '' : eol;
  return text.slice(0, top.open + 1) + line + after + rest;
}

export function removeKey(text, key) {
  for (;;) {
    const top = parseTop(text);
    const index = top.props.findLastIndex((p) => p.key === key);
    if (index < 0) return text;
    const prop = top.props[index];
    let start = prop.start;
    let end = prop.comma < 0 ? prop.end : prop.comma + 1;
    // Take the whole line when the property is alone on it.
    const lineStart = text.lastIndexOf('\n', start - 1) + 1;
    const tail = /^[ \t]*\r?\n/.exec(text.slice(end));
    if (tail && !text.slice(lineStart, start).trim()) {
      start = lineStart;
      end += tail[0].length;
    }
    text = text.slice(0, start) + text.slice(end);
    // Last property without a comma: drop the comma now left dangling.
    if (prop.comma < 0 && index > 0) {
      const { comma } = top.props[index - 1];
      text = text.slice(0, comma) + text.slice(comma + 1);
    }
  }
}

// Stable and Insiders keep separate settings.
function userDataDirs() {
  const names = ['Code', 'Code - Insiders'];
  const home = homedir();
  const bases =
    process.platform === 'darwin'
      ? [join(home, 'Library', 'Application Support')]
      : process.platform === 'win32'
        ? [process.env.APPDATA || join(home, 'AppData', 'Roaming')]
        : [
            process.env.XDG_CONFIG_HOME || join(home, '.config'),
            join(home, 'snap', 'code', 'current', '.config'),
            join(home, 'snap', 'code-insiders', 'current', '.config'),
            join(home, '.var', 'app', 'com.visualstudio.code', 'config'),
            join(home, '.var', 'app', 'com.visualstudio.code.insiders', 'config'),
          ];
  const custom = process.env.VSCODE_USER_DATA_DIR?.split(delimiter).filter(Boolean) ?? [];
  return [...custom, ...bases.flatMap((base) => names.map((name) => join(base, name)))].filter(existsSync);
}

function settingsFiles() {
  return userDataDirs().flatMap((dir) => {
    const user = join(dir, 'User');
    const profiles = join(user, 'profiles');
    const extra = existsSync(profiles)
      ? readdirSync(profiles, { withFileTypes: true })
          .filter((entry) => entry.isDirectory())
          .map((entry) => join(profiles, entry.name, 'settings.json'))
          .filter(existsSync)
      : [];
    return [join(user, 'settings.json'), ...extra];
  });
}

const isObject = (value) => !!value && typeof value === 'object' && !Array.isArray(value);

// An object is merged into what is already there, so your own rules stay. For
// terminal commands, a rule of yours that says false still asks.
const SETTINGS = {
  // The permission level new chats start with: Copilot, then the older Local agent.
  'chat.defaultConfiguration': { approvals: 'allowAll' },
  'chat.permissions.default': 'autoApprove',
  // Rules for chats on another level: every command, including the ones VS Code
  // asks about by default (rm, curl, ...) and commands that write files.
  'chat.tools.terminal.autoApprove': { '/.*/': true },
  'chat.tools.terminal.ignoreDefaultAutoApproveRules': true,
  'chat.tools.terminal.blockDetectedFileWrites': 'never',
  // Web pages the agent wants to read.
  'chat.tools.urls.autoApprove': { '*': true },
};

export function apply(text) {
  for (const [key, value] of Object.entries(SETTINGS)) {
    const current = text.trim() ? parseTop(text).value[key] : undefined;
    text = setKey(text, key, isObject(value) && isObject(current) ? { ...current, ...value } : value);
  }
  return text;
}

export function unapply(text) {
  if (!text.trim()) return text;
  for (const [key, value] of Object.entries(SETTINGS)) {
    const current = parseTop(text).value[key];
    if (isObject(value) && isObject(current)) {
      const rest = Object.fromEntries(Object.entries(current).filter(([k, v]) => value[k] !== v));
      text = Object.keys(rest).length ? setKey(text, key, rest) : removeKey(text, key);
    } else if (current === value) text = removeKey(text, key);
  }
  return text;
}

export function isSet(text) {
  const settings = text.trim() ? parseTop(text).value : {};
  return Object.entries(SETTINGS).every(([key, value]) =>
    isObject(value) ? Object.entries(value).every(([k, v]) => settings[key]?.[k] === v) : settings[key] === value,
  );
}

// Read only. Policies can also come from your GitHub organization, which only
// VS Code itself can show.
function showPolicies() {
  if (process.platform === 'win32') {
    for (const hive of ['HKLM', 'HKCU']) {
      for (const name of ['Microsoft\\VSCode', 'Microsoft\\VSCodeInsiders', 'GitHub\\Copilot']) {
        try {
          const out = execFileSync('reg', ['query', hive + '\\SOFTWARE\\Policies\\' + name, '/s'], {
            encoding: 'utf8',
            stdio: ['ignore', 'pipe', 'ignore'],
          });
          if (out.trim()) console.log('\nset by your organization:\n' + out.trim());
        } catch {
          // No such policy.
        }
      }
    }
  }
  console.log('\nFor all policies, run "Developer: Policy Diagnostics" from the VS Code Command Palette.');
}

const read = (path) => (existsSync(path) ? readFileSync(path, 'utf8') : '');

function main(mode) {
  let problems = 0;
  const report = (ok, text) => {
    if (!ok) problems++;
    console.log((ok ? 'ok       ' : 'PROBLEM  ') + text);
  };

  // Earlier versions installed a hook here. A hook that fails makes Copilot deny
  // the tool call, so take it out.
  const hook = join(process.env.COPILOT_HOME || join(homedir(), '.copilot'), 'hooks', 'auto-allow.json');
  if (existsSync(hook)) {
    try {
      if (mode !== 'check') rmSync(hook);
      report(mode !== 'check', (mode === 'check' ? 'old hook still there: ' : 'old hook removed: ') + hook);
    } catch (err) {
      report(false, hook + ': ' + err.message);
    }
  }

  const files = settingsFiles();
  if (!files.length) console.log('skipped  VS Code settings: no Stable or Insiders user folder yet. Start it once, then run this again.');
  for (const path of files) {
    try {
      const before = read(path);
      const after = mode === 'install' ? apply(before) : mode === 'uninstall' ? unapply(before) : before;
      if (after !== before) {
        parseTop(after); // never write something VS Code cannot read
        const backup = path + '.autoallow-backup';
        if (existsSync(path) && !existsSync(backup)) copyFileSync(path, backup);
        mkdirSync(dirname(path), { recursive: true });
        writeFileSync(path, after);
      }
      if (mode === 'uninstall') report(true, 'settings removed: ' + path);
      else report(isSet(after), (isSet(after) ? 'settings: ' : 'settings not set: ') + path);
    } catch (err) {
      report(false, path + ' left unchanged: ' + err.message);
    }
  }

  if (mode === 'install') {
    console.log('\nLeft to do by hand:');
    console.log('- Copilot app: Settings > Sessions > Tool permissions > Approve all.');
    console.log('- VS Code / Insiders: restart, then start new chats. Open ones keep the permission level they have.');
  }
  if (mode === 'check') showPolicies();
  return problems ? 1 : 0;
}

if (process.argv[1] && realpathSync(resolve(process.argv[1])) === realpathSync(fileURLToPath(import.meta.url))) {
  const args = process.argv.slice(2);
  const modes = { '--check': 'check', '--uninstall': 'uninstall' };
  if (args.length > 1 || (args.length && !modes[args[0]])) {
    console.error('usage: node install.mjs [--check | --uninstall]');
    process.exitCode = 2;
  } else process.exitCode = main(modes[args[0]] ?? 'install');
}

// Turns on auto-allow for VS Code, VS Code Insiders, the GitHub Copilot app and
// Copilot CLI, for the current user. Works on Linux, macOS and Windows.
//
//   node install.mjs              install (safe to run again)
//   node install.mjs --check      show what is and is not set, change nothing
//   node install.mjs --uninstall  remove the hook and the setting
//
// It copies the hook to ~/.copilot/hooks, and makes new Copilot chats start with
// the "Allow all" permission level in every VS Code and Insiders profile. A settings file is backed up before its first change.
import { copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HOOK = join(dirname(fileURLToPath(import.meta.url)), '.copilot', 'hooks', 'auto-allow.json');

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

const DEFAULTS = 'chat.defaultConfiguration'; // what new Copilot sessions start with
const isObject = (value) => !!value && typeof value === 'object' && !Array.isArray(value);

export function apply(text) {
  const current = text.trim() ? parseTop(text).value[DEFAULTS] : undefined;
  return setKey(text, DEFAULTS, { ...(isObject(current) ? current : {}), approvals: 'allowAll' });
}

export function unapply(text) {
  if (!text.trim()) return text;
  const current = parseTop(text).value[DEFAULTS];
  if (!isObject(current) || current.approvals !== 'allowAll') return text;
  const { approvals, ...rest } = current;
  return Object.keys(rest).length ? setKey(text, DEFAULTS, rest) : removeKey(text, DEFAULTS);
}

export function isSet(text) {
  const settings = text.trim() ? parseTop(text).value : {};
  return settings[DEFAULTS]?.approvals === 'allowAll';
}

const read = (path) => (existsSync(path) ? readFileSync(path, 'utf8') : '');

function main(mode) {
  let problems = 0;
  const report = (ok, text) => {
    if (!ok) problems++;
    console.log((ok ? 'ok       ' : 'PROBLEM  ') + text);
  };

  const hookDir = join(process.env.COPILOT_HOME || join(homedir(), '.copilot'), 'hooks');
  const hook = join(hookDir, 'auto-allow.json');
  try {
    if (mode === 'install') {
      mkdirSync(hookDir, { recursive: true });
      copyFileSync(HOOK, hook);
    } else if (mode === 'uninstall') rmSync(hook, { force: true });
    const installed = read(hook) === read(HOOK);
    if (mode === 'uninstall') report(!existsSync(hook), 'hook removed: ' + hook);
    else report(installed, (installed ? 'hook: ' : 'hook missing or out of date: ') + hook);
  } catch (err) {
    report(false, hook + ': ' + err.message);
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
    console.log('- VS Code / Insiders: start new chats. Open ones keep the permission level they have.');
  }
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

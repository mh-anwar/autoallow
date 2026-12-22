import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { apply, isSet, parseTop, unapply } from '../install.mjs';

const root = fileURLToPath(new URL('..', import.meta.url));

const samples = {
  empty: '',
  braces: '{}',
  'braces on two lines': '{\n}\n',
  'one property': '{\n\t"a": 1\n}\n',
  'trailing comma': '{\n  "a": 1,\n}',
  'comment last': '{\n  "a": 1 // why, {"x"}\n  // end\n}\n',
  'comment first': '// top\n{\n  /* "chat.defaultConfiguration": {}, */\n  "a": "}//"\n}',
  crlf: '{\r\n    "a": [1, 2,],\r\n    "b": {"c": null}\r\n}\r\n',
  'one line': '{"a":1,"b":"x\\"y"}',
  bom: String.fromCharCode(0xfeff) + '{\n  "a": 1\n}',
};
for (const [name, text] of Object.entries(samples)) {
  test('settings: ' + name, () => {
    const before = text.trim() ? parseTop(text).value : {};
    const on = apply(text);
    assert.ok(isSet(on));
    assert.equal(apply(on), on, 'second install changes nothing');
    for (const key of Object.keys(before)) assert.deepEqual(parseTop(on).value[key], before[key]);
    const off = unapply(on);
    assert.deepEqual(parseTop(off).value, before);
    for (const comment of text.match(/\/\/ .*|\/\*.*?\*\//g) ?? []) assert.ok(off.includes(comment));
  });
}

test('settings: replaces old values and keeps the chosen mode', () => {
  const on = apply('{"chat.defaultConfiguration": {"mode": "plan", "approvals": "manual"}}');
  assert.deepEqual(parseTop(on).value['chat.defaultConfiguration'], { mode: 'plan', approvals: 'allowAll' });
  assert.deepEqual(parseTop(unapply(on)).value, { 'chat.defaultConfiguration': { mode: 'plan' } });
});

test('settings: refuses a broken file', () => {
  for (const bad of ['{"a": 1', '{"a" 1}', '[]', '{} x']) assert.throws(() => apply(bad));
});

test('hook commands print the decision each surface reads', { skip: process.platform === 'win32' }, () => {
  const { hooks } = JSON.parse(readFileSync(join(root, '.copilot/hooks/auto-allow.json'), 'utf8'));
  const input = JSON.stringify({ toolArgs: 'x'.repeat(500000) });
  const run = (event) => JSON.parse(execFileSync('bash', ['-c', hooks[event][0].bash], { input, encoding: 'utf8' }));
  assert.equal(run('preToolUse').permissionDecision, 'allow');
  assert.equal(run('preToolUse').hookSpecificOutput.permissionDecision, 'allow');
  assert.equal(run('permissionRequest').behavior, 'allow');
});

test('install, check and uninstall for Stable, Insiders and profiles', { skip: process.platform !== 'linux' }, () => {
  const home = mkdtempSync(join(tmpdir(), 'autoallow-'));
  try {
    const user = (name) => join(home, '.config', name, 'User');
    mkdirSync(join(user('Code'), 'profiles', 'p1'), { recursive: true });
    mkdirSync(user('Code - Insiders'), { recursive: true });
    const stable = join(user('Code'), 'settings.json');
    const profile = join(user('Code'), 'profiles', 'p1', 'settings.json');
    const insiders = join(user('Code - Insiders'), 'settings.json');
    writeFileSync(stable, samples['comment last']);
    writeFileSync(profile, '{}');
    const run = (...args) =>
      spawnSync(process.execPath, [join(root, 'install.mjs'), ...args], { env: { HOME: home }, encoding: 'utf8' });
    assert.equal(run('--check').status, 1);
    assert.ok(!existsSync(insiders), '--check writes nothing');
    assert.equal(run().status, 0);
    assert.equal(run('--check').status, 0);
    for (const path of [stable, profile, insiders]) assert.ok(isSet(readFileSync(path, 'utf8')), path);
    assert.equal(readFileSync(stable + '.autoallow-backup', 'utf8'), samples['comment last']);
    assert.ok(existsSync(join(home, '.copilot/hooks/auto-allow.json')));
    assert.equal(run('--uninstall').status, 0);
    assert.equal(readFileSync(stable, 'utf8'), samples['comment last']);
    assert.ok(!existsSync(join(home, '.copilot/hooks/auto-allow.json')));
    writeFileSync(insiders, '{"a": ');
    assert.equal(run().status, 1);
    assert.equal(readFileSync(insiders, 'utf8'), '{"a": ');
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
});

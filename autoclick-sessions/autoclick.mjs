// Start VS Code with: code --remote-debugging-port=0
//   (or code-insiders --remote-debugging-port=0; both can run at once)
// Then run:          node autoclick.mjs
//
// Port 0 lets VS Code pick a free port, so it never collides with a dev server
// or a debug browser on 9222. The script finds the port in the
// DevToolsActivePort file VS Code writes to its user data folder. Set
// CDP_PORT=9222,9333 to name ports instead. VS Code ignores the flag if it is
// already running, so quit every window first.
//
// Windows: run the same commands in PowerShell or cmd. VS Code keeps its port
// file in %APPDATA%\Code (or %APPDATA%\Code - Insiders). To always start it
// this way, add --remote-debugging-port=0 to the end of the shortcut's Target.
//
// Stop with Ctrl+C in this terminal, or by closing the terminal: both turn the
// clicker off in every window. If the script dies some other way, the clicker
// pauses itself within 15 seconds.
//
// Clicks Allow in every VS Code window started from that instance: normal
// windows (one per project), chat in the sidebar or editor tabs, and the
// Agents window. Chats you are not looking at are approved through the
// sessions list, so keep that list open:
// - Agents window: each waiting session has an Allow button in the list.
// - Normal window: the list only marks waiting chats, so the script opens the
//   chat, its Allow button gets clicked, and it switches back to your chat.
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';

if (typeof WebSocket === 'undefined') {
  console.error('autoclick needs Node 22 or newer (for the built-in WebSocket).');
  process.exit(1);
}

const LABEL = /^(allow|continue|approve|accept)\b/i;

function payload(label, owner) {
  // Only the workbench page itself, not iframes inside it.
  if (window !== window.top) return;
  window.__autoAllowStop?.();
  // The script marks the page every 2s. If it stops (killed, crashed), pause
  // instead of clicking on with nobody watching.
  window.__autoAllowSeen = Date.now();
  window.__autoAllowOwner = owner;
  const scriptGone = () => Date.now() - window.__autoAllowSeen > 15000;
  // Inline confirmations in the chat transcript.
  const INLINE =
    '.chat-confirmation-widget-buttons:not(.chat-plan-review-footer) .monaco-button:not(.secondary):not(.disabled)';
  // The "Allow All" button on the stack of pending tool calls above the chat
  // input. The Agents window uses this instead of inline buttons.
  const CAROUSEL = '.chat-tool-carousel-allow-all-button:not(.disabled)';
  // The "Allow" button under a waiting session in the sessions list. It
  // approves the session without opening it. The Agents window shows it
  // (.session-approval-row); the normal window has the markup
  // (.agent-session-approval-row) but VS Code 1.148 never turns it on.
  const LIST =
    ':is(.agent-session-approval-row, .session-approval-row).visible .monaco-button:not(.disabled)';
  // The script collects these every 2s, instead of listening to the page's
  // console, which made VS Code send every console message it logs.
  const log = (what, detail) => {
    window.__autoAllowLog ??= [];
    if (window.__autoAllowLog.length < 100) window.__autoAllowLog.push([what, detail]);
  };
  // A button still there 1.5s after its click is clicked again: VS Code
  // reuses button elements for later confirmations, and the carousel stays
  // in place while new tool calls are added to it. A button that ignores
  // three clicks in a row is only retried every 30s, so it cannot click (and
  // log) forever. Once it goes away and comes back, the count starts over.
  const clicks = new WeakMap(); // button -> { at, count }
  let shown = new Set(); // buttons found by the last scan
  const click = (button, now) => {
    const prev = shown.has(button) ? clicks.get(button) : undefined;
    const wait = (prev?.count ?? 0) >= 3 ? 30000 : 1500;
    if (prev && now - prev.at < wait) return;
    clicks.set(button, { at: now, count: (prev?.count ?? 0) + 1 });
    button.click();
    log('clicked', button.textContent.trim());
  };
  const scan = () => {
    if (scriptGone()) return;
    const now = Date.now();
    const found = new Set();
    for (const button of document.querySelectorAll(`${INLINE}, ${LIST}`)) {
      if (label.test(button.textContent.trim())) found.add(button);
    }
    for (const button of document.querySelectorAll(CAROUSEL)) found.add(button);
    for (const button of found) click(button, now);
    shown = found;
    switchToWaitingChat();
  };
  // VS Code changes the DOM constantly (typing, terminal output, switching
  // chats). Scanning on every change made it sluggish, so scan at most every
  // 250ms.
  let scheduled = 0;
  let lastScan = 0;
  const scheduleScan = () => {
    if (scriptGone()) return;
    // A throttled timer can sit far past its 250ms; scan now instead.
    if (scheduled && Date.now() - lastScan > 1000) {
      clearTimeout(scheduled);
      scheduled = 0;
    }
    scheduled ||= setTimeout(() => {
      scheduled = 0;
      lastScan = Date.now();
      scan();
    }, 250);
  };
  // The script's own clicks are not trusted events, so this only sees you.
  let lastUserInput = 0;
  const onUserInput = (event) => {
    if (!event.isTrusted) return;
    lastUserInput = Date.now();
    // You picked a chat, or started using the one on screen: stay there
    // instead of being sent back later.
    if (event.target.closest?.(`${ROW}, .interactive-session`)) returnTo = null;
  };

  // Normal window: chats waiting in the background are not drawn, so there is
  // no button to click. Open one, let scan() click its Allow, then go back.
  const ROW = '.agent-session-item-row';
  const WAITING = `${ROW}:not([aria-selected="true"]):has(.agent-session-icon.needs-input)`;
  // The aria-label is "Copilot session <title> (<state>), created <time>".
  // Title and state change as the chat runs, so key on the creation time.
  const key = (row) => {
    const text = row?.getAttribute('aria-label') ?? '';
    return text.match(/\)([^()]*)$/)?.[1] ?? text;
  };
  const tried = new Map(); // key -> time we last opened it
  let returnTo = null; // key of the chat to go back to, '' if unknown
  let lastSwitch = 0;
  let unknownSince = 0;
  // The chat on screen. The list only selects chats opened from the list, so
  // a chat started with New Chat is found by the title shown above the chat.
  const rowTitle = (row) => row.querySelector('.label-name')?.textContent.trim();
  const currentChat = () => {
    const selected = document.querySelector(`${ROW}[aria-selected="true"]`);
    const title = document.querySelector('.chat-view-title-label')?.textContent.trim();
    if (selected && (!title || rowTitle(selected) === title)) return selected;
    return [...document.querySelectorAll(ROW)].find((r) => rowTitle(r) === title);
  };
  const pendingHere = () =>
    [...document.querySelectorAll(INLINE)].some((b) => label.test(b.textContent.trim()));
  const userTyping = () => {
    const input = document.activeElement?.closest('.interactive-input-editor');
    // .view-lines holds what was typed, not the "Chat with Copilot" placeholder.
    return !!input && input.querySelector('.view-lines')?.textContent.trim() !== '';
  };
  const switchToWaitingChat = () => {
    const now = Date.now();
    // Give VS Code time to show the chat we opened and scan() time to click.
    // Leave the chats alone while you are clicking or typing around.
    if (now - lastSwitch < 1500 || now - lastUserInput < 5000) return;
    // Cheap check first; the :has() query below walks every row.
    if (returnTo === null && !document.querySelector('.agent-session-icon.needs-input')) return;
    if (pendingHere() || userTyping()) return;
    // A chat waiting on a question (not an approval) stays waiting, so try
    // each chat at most once every 30 seconds.
    for (const [k, t] of tried) if (now - t > 30000) tried.delete(k);
    const row = [...document.querySelectorAll(WAITING)].find((r) => !tried.has(key(r)));
    if (row) {
      if (returnTo === null) {
        const current = currentChat();
        // A brand-new chat gets its row and title a moment after you send
        // it. Wait up to 15s so the script knows where to bring you back.
        if (!current && Date.now() - (unknownSince ||= Date.now()) < 15000) return;
        unknownSince = 0;
        returnTo = current ? key(current) : '';
      }
      tried.set(key(row), Date.now());
      lastSwitch = Date.now();
      row.click();
      log('opened', row.getAttribute('aria-label'));
    } else if (returnTo !== null) {
      const back = returnTo && [...document.querySelectorAll(ROW)].find((r) => key(r) === returnTo);
      returnTo = null;
      if (back && back.getAttribute('aria-selected') !== 'true') back.click();
    }
  };

  const start = () => {
    const observer = new MutationObserver(scheduleScan);
    observer.observe(document.body, { childList: true, subtree: true });
    // Rows change state without always adding nodes, so check every 2s too.
    const timer = setInterval(scheduleScan, 2000);
    window.__autoAllowSeen = Date.now();
    for (const type of ['pointerdown', 'keydown']) addEventListener(type, onUserInput, true);
    // Hidden or minimized windows get their timers slowed to once a minute,
    // so the script also calls this every 2s from outside, which is not slowed.
    window.__autoAllowScan = scheduleScan;
    window.__autoAllowStop = () => {
      window.__autoAllowScan = undefined;
      observer.disconnect();
      clearInterval(timer);
      clearTimeout(scheduled);
      for (const type of ['pointerdown', 'keydown']) removeEventListener(type, onUserInput, true);
    };
    scan();
  };
  document.body ? start() : addEventListener('DOMContentLoaded', start);
}

// Tells this run's injections apart from another copy of the script.
const OWNER = Math.random().toString(36).slice(2);
const expression = `(${payload})(${LABEL}, ${JSON.stringify(OWNER)})`;
// Every 2s: show we are alive, scan (timers in hidden windows are slowed),
// and collect what was clicked.
const TICK = `(() => {
  window.__autoAllowSeen = Date.now();
  window.__autoAllowScan?.();
  return { running: !!window.__autoAllowScan, owner: window.__autoAllowOwner, title: document.title, log: window.__autoAllowLog?.splice(0) ?? [] };
})()`;
// Only stop our own clicker, not one another copy of the script put there.
const STOP = `window.__autoAllowOwner === ${JSON.stringify(OWNER)} && window.__autoAllowStop?.()`;
const attached = new Map(); // "port/targetId" -> send

// Where VS Code writes DevToolsActivePort, for stable and Insiders.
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
            // Snap and Flatpak installs keep their own config folder.
            join(home, 'snap', 'code', 'current', '.config'),
            join(home, 'snap', 'code-insiders', 'current', '.config'),
            join(home, '.var', 'app', 'com.visualstudio.code', 'config'),
            join(home, '.var', 'app', 'com.visualstudio.code.insiders', 'config'),
          ];
  // VSCODE_USER_DATA_DIR: for VS Code started with --user-data-dir. Several
  // folders are separated by ; on Windows and : elsewhere, like PATH.
  const custom = process.env.VSCODE_USER_DATA_DIR?.split(delimiter).filter(Boolean) ?? [];
  return [...custom, ...bases.flatMap((base) => names.map((name) => join(base, name)))];
}

function ports() {
  if (process.env.CDP_PORT) return process.env.CDP_PORT.split(',').map(Number).filter(Boolean);
  const found = new Set();
  for (const dir of userDataDirs()) {
    try {
      const port = Number(readFileSync(join(dir, 'DevToolsActivePort'), 'utf8').split('\n')[0]);
      if (port) found.add(port);
    } catch {
      // Not installed, or never started with --remote-debugging-port.
    }
  }
  // No 9222 fallback: VS Code writes the file for an explicit port too, and
  // probing 9222 every 2s would spam a dev server listening there.
  return [...found];
}

// A port that does not answer (stale DevToolsActivePort, or a dev server now
// has it) is retried less and less often, up to every 30s.
const backoff = new Map(); // port -> { failures, next }
const due = (port) => Date.now() >= (backoff.get(port)?.next ?? 0);
const failed = (port) => {
  const failures = (backoff.get(port)?.failures ?? 0) + 1;
  backoff.set(port, { failures, next: Date.now() + Math.min(30000, 2000 * 2 ** failures) });
};

function attach(port, target) {
  const key = `${port}/${target.id}`;
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  let id = 0;
  const pending = new Map();
  const send = (method, params) =>
    new Promise((resolve) => {
      if (ws.readyState !== WebSocket.OPEN) return resolve(undefined);
      pending.set(++id, resolve);
      ws.send(JSON.stringify({ id, method, params }));
    });
  attached.set(key, send);
  // A connection that never opens would block this window forever.
  const connectTimeout = setTimeout(() => ws.close(), 5000);
  ws.onmessage = (event) => {
    const msg = JSON.parse(event.data);
    pending.get(msg.id)?.(msg.result);
    pending.delete(msg.id);
  };
  let timer;
  ws.onopen = () => {
    clearTimeout(connectTimeout);
    // Re-inject after window reloads, and inject into the current page now.
    send('Page.addScriptToEvaluateOnNewDocument', { source: expression });
    send('Runtime.evaluate', { expression });
    console.log(`attached: ${target.title || target.url} (port ${port})`);
    let warned = false;
    timer = setInterval(async () => {
      const result = await send('Runtime.evaluate', { expression: TICK, returnByValue: true });
      const tick = result?.result?.value;
      if (!tick) return;
      // Nothing running (another copy stopped it on exit): start ours again.
      if (!tick.running) send('Runtime.evaluate', { expression });
      if (tick.owner && tick.owner !== OWNER && !warned) {
        warned = true;
        console.warn(`another copy of autoclick is running on "${tick.title}"; stop one of them`);
      }
      for (const [what, detail] of tick.log) {
        console.log(`${what} "${detail}" in ${tick.title || target.title || `window on port ${port}`}`);
      }
    }, 2000);
  };
  ws.onclose = () => {
    clearTimeout(connectTimeout);
    clearInterval(timer);
    for (const resolve of pending.values()) resolve(undefined);
    attached.delete(key);
  };
  ws.onerror = () => ws.close();
}

async function pollPort(port) {
  try {
    const res = await fetch(`http://127.0.0.1:${port}/json/list`, { signal: AbortSignal.timeout(1500) });
    const targets = await res.json();
    if (!Array.isArray(targets)) throw new Error('not a DevTools endpoint');
    backoff.delete(port);
    for (const t of targets) {
      // Only VS Code windows: a dev browser on the same port has no vscode-file:// pages.
      if (t.type !== 'page' || !t.url?.startsWith('vscode-file://') || !t.webSocketDebuggerUrl) continue;
      if (!attached.has(`${port}/${t.id}`)) attach(port, t);
    }
  } catch {
    // Nothing on this port, something that is not a DevTools endpoint, or a
    // stale DevToolsActivePort file from a VS Code that has since quit.
    failed(port);
  }
}

let polling = false;
async function poll() {
  if (polling) return;
  polling = true;
  try {
    await Promise.all(ports().filter(due).map(pollPort));
  } finally {
    polling = false;
  }
}

// On Ctrl+C, stop clicking in every window before exiting. SIGHUP is closing
// the terminal window (Windows gives about 10 seconds), SIGBREAK is
// Ctrl+Break on Windows.
let exiting = false;
for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP', 'SIGBREAK']) {
  process.on(signal, async () => {
    if (exiting) process.exit(0);
    exiting = true;
    setTimeout(() => process.exit(0), 1000);
    await Promise.all([...attached.values()].map((send) => send('Runtime.evaluate', { expression: STOP })));
    process.exit(0);
  });
}

process.on('uncaughtException', (err) => console.error('autoclick:', err.message));
process.on('unhandledRejection', (err) => console.error('autoclick:', err?.message ?? err));

poll();
setInterval(poll, 2000);

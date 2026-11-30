// Start VS Code with: code --remote-debugging-port=9222
// Then run:          node autoclick.mjs
//
// Clicks Allow in every VS Code window started from that instance: normal
// windows (one per project), chat in the sidebar or editor tabs, and the
// Agents window. Chats you are not looking at are approved through the
// sessions list, so keep that list open:
// - Agents window: each waiting session has an Allow button in the list.
// - Normal window: the list only marks waiting chats, so the script opens the
//   chat, its Allow button gets clicked, and it switches back to your chat.
const PORT = Number(process.env.CDP_PORT || 9222);
const LABEL = /^(allow|continue|approve|accept)\b/i;

function payload(label) {
  window.__autoAllowStop?.();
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
  const click = (button) => {
    button.click();
    console.log('[autoallow] clicked:', button.textContent.trim());
  };
  const scan = () => {
    for (const button of document.querySelectorAll(`${INLINE}, ${LIST}`)) {
      if (button.dataset.autoAllowed || !label.test(button.textContent.trim())) continue;
      button.dataset.autoAllowed = '1';
      click(button);
    }
    // The carousel stays in place while new tool calls are added to it, so
    // click it again when it is still there a second later.
    for (const button of document.querySelectorAll(CAROUSEL)) {
      if (Date.now() - Number(button.dataset.autoAllowed || 0) < 1000) continue;
      button.dataset.autoAllowed = String(Date.now());
      click(button);
    }
    switchToWaitingChat();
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
    // Give VS Code time to show the chat we opened and scan() time to click.
    if (Date.now() - lastSwitch < 1500 || pendingHere() || userTyping()) return;
    // A chat waiting on a question (not an approval) stays waiting, so try
    // each chat at most once every 30 seconds.
    const row = [...document.querySelectorAll(WAITING)].find(
      (r) => Date.now() - (tried.get(key(r)) || 0) > 30000,
    );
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
      console.log('[autoallow] opened waiting chat:', row.getAttribute('aria-label'));
    } else if (returnTo !== null) {
      const back = returnTo && [...document.querySelectorAll(ROW)].find((r) => key(r) === returnTo);
      returnTo = null;
      if (back && back.getAttribute('aria-selected') !== 'true') back.click();
    }
  };

  const start = () => {
    const observer = new MutationObserver(scan);
    observer.observe(document.body, { childList: true, subtree: true });
    // Rows change state without always adding nodes, so check every 2s too.
    const timer = setInterval(scan, 2000);
    window.__autoAllowStop = () => {
      observer.disconnect();
      clearInterval(timer);
    };
    scan();
  };
  document.body ? start() : addEventListener('DOMContentLoaded', start);
}

const expression = `(${payload})(${LABEL})`;
const STOP = 'window.__autoAllowStop?.()';
const attached = new Map();

function attach(target) {
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  let id = 0;
  const send = (method, params) =>
    ws.readyState === WebSocket.OPEN && ws.send(JSON.stringify({ id: ++id, method, params }));
  attached.set(target.id, send);
  const attachedAt = Date.now();
  ws.onmessage = (event) => {
    const msg = JSON.parse(event.data);
    // Runtime.enable replays the page's earlier console messages; skip those.
    const fresh = msg.method === 'Runtime.consoleAPICalled' && msg.params.timestamp >= attachedAt;
    const args = fresh ? msg.params.args : [];
    const [what, detail] = args.map((a) => a.value);
    if (what === '[autoallow] clicked:') console.log(`clicked "${detail}" in ${target.title}`);
    if (what === '[autoallow] opened waiting chat:') console.log(`opened "${detail}" in ${target.title}`);
  };
  ws.onopen = () => {
    send('Runtime.enable');
    // Re-inject after window reloads, and inject into the current page now.
    send('Page.addScriptToEvaluateOnNewDocument', { source: expression });
    send('Runtime.evaluate', { expression });
    console.log(`attached: ${target.title || target.url}`);
  };
  ws.onclose = () => attached.delete(target.id);
  ws.onerror = () => ws.close();
}

async function poll() {
  try {
    const targets = await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json();
    for (const t of targets) {
      if (t.type === 'page' && t.url.startsWith('vscode-file://') && !attached.has(t.id)) attach(t);
    }
  } catch {
    // VS Code not running (or not started with --remote-debugging-port) yet.
  }
}

// On Ctrl+C, stop clicking in every window before exiting.
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => {
    for (const send of attached.values()) send('Runtime.evaluate', { expression: STOP });
    setTimeout(() => process.exit(0), 300);
  });
}

poll();
setInterval(poll, 2000);

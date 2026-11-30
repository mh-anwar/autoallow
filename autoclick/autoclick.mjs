// Start VS Code with: code --remote-debugging-port=9222
// Then run:          node autoclick.mjs
const PORT = Number(process.env.CDP_PORT || 9222);
const LABEL = /^(allow|continue|approve|accept)\b/i;

function payload(label) {
  if (window.__autoAllow instanceof MutationObserver) window.__autoAllow.disconnect();
  const SELECTOR =
    '.chat-confirmation-widget-buttons:not(.chat-plan-review-footer) .monaco-button:not(.secondary):not(.disabled)';
  const scan = () => {
    for (const button of document.querySelectorAll(SELECTOR)) {
      if (button.dataset.autoAllowed || !label.test(button.textContent.trim())) continue;
      button.dataset.autoAllowed = '1';
      button.click();
      console.log('[autoallow] clicked:', button.textContent.trim());
    }
  };
  const start = () => {
    window.__autoAllow = new MutationObserver(scan);
    window.__autoAllow.observe(document.body, { childList: true, subtree: true });
    scan();
  };
  document.body ? start() : addEventListener('DOMContentLoaded', start);
}

const expression = `(${payload})(${LABEL})`;
const STOP = 'window.__autoAllow instanceof MutationObserver && window.__autoAllow.disconnect()';
const attached = new Map();

function attach(target) {
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  let id = 0;
  const send = (method, params) =>
    ws.readyState === WebSocket.OPEN && ws.send(JSON.stringify({ id: ++id, method, params }));
  attached.set(target.id, send);
  ws.onmessage = (event) => {
    const msg = JSON.parse(event.data);
    const args = msg.method === 'Runtime.consoleAPICalled' ? msg.params.args : [];
    if (args[0]?.value === '[autoallow] clicked:') console.log(`clicked "${args[1]?.value}" in ${target.title}`);
  };
  ws.onopen = () => {
    send('Runtime.enable');
    // Re-inject after window reloads, and inject into the current page now.
    send('Page.addScriptToEvaluateOnNewDocument', { source: expression });
    send('Runtime.evaluate', { expression });
    console.log(`attached: ${target.title}`);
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

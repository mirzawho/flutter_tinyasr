import { readFile } from 'node:fs/promises';

const profileDirectory = process.argv[2];
const backend = process.argv[3] ?? 'unknown';
const deadline = Date.now() + 180_000;
const pending = new Map();
const exceptions = [];
let sequence = 0;
let lastPageState = null;

async function findPage() {
  while (Date.now() < deadline) {
    try {
      const activePort = Number((await readFile(`${profileDirectory}/DevToolsActivePort`, 'utf8')).split('\n')[0]);
      const debugPort = activePort;
      const targets = await fetch(`http://127.0.0.1:${debugPort}/json`).then((response) => response.json());
      const page = targets.find((target) => target.type === 'page'
        && target.url.startsWith('http://127.0.0.1:')
        && !target.url.includes('tinyasr-lock-smoke=follower'));
      if (page) return page;
    } catch (_) {
      // Chrome may need a moment to create its debugging endpoint.
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error('Chrome DevTools page was not ready.');
}

async function main() {
  const page = await findPage();
  const socket = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => {
    socket.onopen = resolve;
    socket.onerror = reject;
  });
  socket.onmessage = (event) => {
    const message = JSON.parse(event.data);
    if (message.method === 'Runtime.exceptionThrown') {
      const details = message.params.exceptionDetails;
      exceptions.push(`${details.text}: ${details.exception?.description ?? ''}`);
    }
    if (message.id && pending.has(message.id)) {
      const request = pending.get(message.id);
      pending.delete(message.id);
      if (message.error) request.reject(message.error);
      else request.resolve(message.result);
    }
  };

  function send(method, params = {}) {
    const id = ++sequence;
    socket.send(JSON.stringify({ id, method, params }));
    return new Promise((resolve, reject) => pending.set(id, { resolve, reject }));
  }

  await send('Runtime.enable');
  await send('Page.enable');
  while (Date.now() < deadline) {
    const result = await send('Runtime.evaluate', {
      expression: `({status:document.documentElement?.getAttribute('data-tinyasr-smoke'),body:document.body?.innerText,benchmark:document.documentElement?.getAttribute('data-tinyasr-benchmark')})`,
      returnByValue: true,
    });
    const pageState = result.result.value;
    lastPageState = pageState;
    if (pageState.status === 'pass' || pageState.status === 'fail') {
      const status = pageState.status === 'pass' && exceptions.length > 0
        ? 'fail'
        : pageState.status;
      let benchmark = null;
      if (pageState.benchmark) {
        try {
          benchmark = JSON.parse(pageState.benchmark);
        } catch (error) {
          exceptions.push(`Benchmark report JSON was invalid: ${String(error)}`);
        }
      }
      const finalStatus = exceptions.length > 0 ? 'fail' : status;
      console.log(JSON.stringify({ backend, status: finalStatus, evidence: pageState.body, benchmark, exceptions }, null, 2));
      socket.close();
      return finalStatus === 'pass' ? 0 : 1;
    }
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  console.log(JSON.stringify({
    backend,
    status: 'timeout',
    progress: lastPageState?.body ?? null,
    exceptions,
  }, null, 2));
  socket.close();
  return 1;
}

main().then((code) => {
  process.exitCode = code;
}).catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

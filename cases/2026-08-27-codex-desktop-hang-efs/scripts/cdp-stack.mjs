/**
 * cdp-stack.mjs — 通过 Chrome DevTools Protocol 抓取挂起进程的 JS 调用栈
 *
 * 适用场景：Electron / Node 应用启动挂起、主线程 100% CPU，但日志毫无信息。
 *
 * 用法：
 *   1) 带调试端口启动目标应用：
 *        YourApp.exe --inspect=9229
 *   2) 等它卡住，然后运行：
 *        node cdp-stack.mjs [端口]
 *
 * 输出：主线程当前的完整调用栈（函数名 + 脚本 URL + 行列号）。
 *
 * 需要 Node 18+（依赖全局 WebSocket；Node 24 已稳定提供）。
 */

const PORT = process.argv[2] ?? 9229;

const list = await (await fetch(`http://127.0.0.1:${PORT}/json`)).json();
if (!list.length) {
  console.error('调试端口上没有任何 target。应用是否以 --inspect 启动？');
  process.exit(1);
}

// 通常第一个 target 就是主进程
const target = list[0];
console.log(`target: ${target.title || target.url}`);

const ws = new WebSocket(target.webSocketDebuggerUrl);
let msgId = 0;
const pending = new Map();

const send = (method, params = {}) =>
  new Promise((resolve) => {
    const id = ++msgId;
    pending.set(id, resolve);
    ws.send(JSON.stringify({ id, method, params }));
  });

const paused = new Promise((resolve) => {
  ws.addEventListener('message', (ev) => {
    const m = JSON.parse(ev.data);
    if (m.id && pending.has(m.id)) {
      pending.get(m.id)(m.result);
      pending.delete(m.id);
    } else if (m.method === 'Debugger.paused') {
      resolve(m.params);
    }
  });
});

await new Promise((r) => ws.addEventListener('open', r));

await send('Debugger.enable');
await send('Debugger.pause');

// 主线程若在死循环中，可能需要几秒才会在下一个安全点暂停
const timeout = setTimeout(() => {
  console.error('10 秒内未能暂停 —— 主线程可能卡在原生代码里（非 JS 循环）。');
  process.exit(2);
}, 10_000);

const info = await paused;
clearTimeout(timeout);

console.log(`\n暂停原因: ${info.reason}`);
console.log(`调用栈深度: ${info.callFrames.length}\n`);

info.callFrames.forEach((f, i) => {
  const loc = `${f.location.lineNumber}:${f.location.columnNumber}`;
  const url = f.url || '<无 URL>';
  console.log(
    `  #${String(i).padStart(2)}  ${(f.functionName || '(匿名)').padEnd(28)} ${url}:${loc}`
  );
});

// 重复出现的同一函数 = 递归；栈底附近的函数通常就是真正的入口
const names = info.callFrames.map((f) => f.functionName).filter(Boolean);
const dupes = names.filter((n, i) => names.indexOf(n) !== i);
if (dupes.length) {
  console.log(`\n检测到递归: ${[...new Set(dupes)].join(', ')}`);
  console.log('提示: 用 Debugger.getScriptSource 取回源码，用 Runtime.getProperties 读局部变量，');
  console.log('      即可确认它正在处理哪个具体路径 / 对象。');
}

await send('Debugger.resume');
ws.close();

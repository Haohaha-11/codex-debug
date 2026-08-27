/**
 * cdp-exceptions.mjs — 抓取被 try/catch 静默吞掉的异常
 *
 * 这是本案例的关键工具。
 *
 * 调用栈只能告诉你「卡在哪一行」，无法告诉你「为什么」——
 * 当代码有兜底逻辑（catch 后改用其他方式重试）时，真正的错误永远不会冒泡，
 * 日志里也不会有任何痕迹。
 *
 * Debugger.setPauseOnExceptions {state:'all'} 会在**每一个**异常抛出点暂停，
 * 包括那些马上就要被 catch 掉的。这往往是唯一能看到真实错误的手段。
 *
 * 用法：
 *   YourApp.exe --inspect=9229
 *   node cdp-exceptions.mjs [端口] [函数名过滤正则]
 *
 * 示例（只关心特定函数里抛出的异常）：
 *   node cdp-exceptions.mjs 9229 "copyFile|extract|stage"
 */

const PORT = process.argv[2] ?? 9229;
const FILTER = process.argv[3] ? new RegExp(process.argv[3]) : null;

const list = await (await fetch(`http://127.0.0.1:${PORT}/json`)).json();
if (!list.length) {
  console.error('调试端口上没有任何 target。');
  process.exit(1);
}

const ws = new WebSocket(list[0].webSocketDebuggerUrl);
let msgId = 0;
const pending = new Map();

const send = (method, params = {}) =>
  new Promise((resolve) => {
    const id = ++msgId;
    pending.set(id, resolve);
    ws.send(JSON.stringify({ id, method, params }));
  });

let caught = 0;
const MAX = 5;   // 抓够就退出，避免刷屏

ws.addEventListener('message', async (ev) => {
  const m = JSON.parse(ev.data);

  if (m.id && pending.has(m.id)) {
    pending.get(m.id)(m.result);
    pending.delete(m.id);
    return;
  }

  if (m.method !== 'Debugger.paused') return;
  if (m.params.reason !== 'exception' && m.params.reason !== 'promiseRejection') {
    await send('Debugger.resume');
    return;
  }

  const frames = m.params.callFrames ?? [];
  const names = frames.map((f) => f.functionName).join(' ');

  // 与本次故障无关的异常直接放行
  if (FILTER && !FILTER.test(names)) {
    await send('Debugger.resume');
    return;
  }

  caught++;
  console.log(`\n${'='.repeat(60)}`);
  console.log(`异常 #${caught}`);

  // 展开异常对象的属性 —— errno / code / syscall 都在这里
  const objId = m.params.data?.objectId;
  if (objId) {
    const props = await send('Runtime.getProperties', {
      objectId: objId,
      ownProperties: true,
    });
    for (const p of props.result ?? []) {
      const v = p.value?.value ?? p.value?.description ?? '';
      if (v !== '') console.log(`  ${p.name.padEnd(10)}: ${v}`);
    }
  } else {
    console.log(`  ${m.params.data?.description ?? '(无异常对象)'}`);
  }

  console.log('  调用栈:');
  frames.slice(0, 8).forEach((f, i) => {
    console.log(
      `    #${i} ${(f.functionName || '(匿名)').padEnd(24)} ${f.url}:${f.location.lineNumber}`
    );
  });

  await send('Debugger.resume');

  if (caught >= MAX) {
    console.log(`\n已抓取 ${MAX} 个异常，退出。`);
    await send('Debugger.setPauseOnExceptions', { state: 'none' });
    ws.close();
    process.exit(0);
  }
});

await new Promise((r) => ws.addEventListener('open', r));
await send('Debugger.enable');
await send('Debugger.setPauseOnExceptions', { state: 'all' });

console.log('已启用全异常断点，等待异常抛出…');
if (FILTER) console.log(`过滤器: ${FILTER}`);
console.log('（若目标处于重试循环中，异常通常会立刻出现）');

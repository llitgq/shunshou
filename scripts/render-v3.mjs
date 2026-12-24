#!/usr/bin/env node
// 顺手宣传片 v3 · CDP 逐帧渲染器（确定性 seek → 截图）
// 用法: node scripts/render-v3.mjs [起始帧] [结束帧]
// 前置: Chrome CDP 127.0.0.1:9222 已运行（勿重启 Chrome）
import { writeFileSync, mkdirSync, existsSync } from 'fs';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';

const FPS = 25, DUR = 63;
const FRAMES = FPS * DUR; // 1575
const here = dirname(fileURLToPath(import.meta.url));
const proj = resolve(here, '..');
const OUT = resolve(proj, '宣传片/帧-v3');
const HTML = resolve(proj, '宣传片/html-v3/顺手-宣传片-v3.html');
const [argStart, argEnd] = process.argv.slice(2).map(Number);
const F0 = Number.isFinite(argStart) ? argStart : 0;
const F1 = Number.isFinite(argEnd) ? argEnd + 1 : FRAMES;

if (!existsSync(HTML)) { console.error('找不到自包含 HTML，先跑 node scripts/build-v3.mjs'); process.exit(1); }
mkdirSync(OUT, { recursive: true });

const sleep = ms => new Promise(r => setTimeout(r, ms));

const ver = await (await fetch('http://127.0.0.1:9222/json/version')).json();
const ws = new WebSocket(ver.webSocketDebuggerUrl);
await new Promise((res, rej) => { ws.onopen = res; ws.onerror = e => rej(new Error('连不上 Chrome 9222: ' + e.message)); });
let mid = 0; const pend = new Map();
ws.onmessage = ev => {
  const m = JSON.parse(ev.data);
  if (m.id && pend.has(m.id)) {
    const { resolve: rs, reject: rj } = pend.get(m.id); pend.delete(m.id);
    m.error ? rj(new Error(m.error.message)) : rs(m.result);
  }
};
const send = (method, params = {}, sessionId, timeoutMs = 20000) => new Promise((resolve, reject) => {
  const i = ++mid; pend.set(i, { resolve, reject });
  ws.send(JSON.stringify({ id: i, method, params, ...(sessionId ? { sessionId } : {}) }));
  setTimeout(() => { if (pend.has(i)) { pend.delete(i); reject(new Error(`Timeout: ${method}`)); } }, timeoutMs);
});

// 开渲染页签（file://）
const { targetId } = await send('Target.createTarget', { url: 'file://' + encodeURI(HTML).replace(/#/g, '%23'), background: true });
try {
  const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
  await send('Page.enable', {}, sessionId);
  await send('Runtime.enable', {}, sessionId);
  await send('Emulation.setDeviceMetricsOverride', { width: 1920, height: 1080, deviceScaleFactor: 1, mobile: false }, sessionId);
  await send('Emulation.setFocusEmulationEnabled', { enabled: true }, sessionId);
  await send('Page.setWebLifecycleState', { state: 'active' }, sessionId);
  // 等页面就绪
  let ready = false;
  for (let i = 0; i < 60; i++) {
    const r = await send('Runtime.evaluate', { expression: 'document.readyState + "|" + (typeof window.seek)', returnByValue: true }, sessionId).catch(() => null);
    if (r?.result?.value === 'complete|function') { ready = true; break; }
    await sleep(150);
  }
  if (!ready) throw new Error('页面加载超时');
  // 进入渲染模式（停 RAF 自动播放），验证 seek 确定性
  const chk = await send('Runtime.evaluate', {
    expression: `window.RENDER_MODE = true; window.seek(4000); window.seek(8000); document.querySelector('.feat') ? 'ok' : 'no-feat'`,
    returnByValue: true,
  }, sessionId);
  if (chk.result.value !== 'ok') throw new Error('自检失败: ' + chk.result.value);

  const t0 = Date.now();
  for (let i = F0; i < F1; i++) {
    const ms = (i / FPS * 1000).toFixed(1);
    await send('Runtime.evaluate', {
      expression: `window.seek(${ms}); new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))`,
      awaitPromise: true, returnByValue: true,
    }, sessionId);
    const { data } = await send('Page.captureScreenshot', { format: 'jpeg', quality: 92 }, sessionId);
    writeFileSync(`${OUT}/f_${String(i).padStart(5, '0')}.jpg`, Buffer.from(data, 'base64'));
    if (i === F0 || i % 50 === 0 || i === F1 - 1) {
      const el = ((Date.now() - t0) / 1000).toFixed(0);
      console.log(`帧 ${i}/${F1 - 1} (${((i + 1) / F1 * 100).toFixed(0)}%) 累计 ${el}s`);
    }
  }
  console.log(`渲染完成: ${OUT} 共 ${F1 - F0} 帧`);
} finally {
  await send('Target.closeTarget', { targetId }).catch(() => {});
  ws.close();
}

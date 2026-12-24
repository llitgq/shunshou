#!/usr/bin/env node
// 顺手宣传片 v3 · 构建自包含 HTML（注入 base64 资产 + timeline.js）
// 用法: node scripts/build-v3.mjs
import { readFileSync, writeFileSync, readdirSync } from 'fs';
import { resolve, dirname } from 'path';
import { fileURLToPath } from 'url';

const here = dirname(fileURLToPath(import.meta.url));
const proj = resolve(here, '..');
const tplPath = resolve(proj, '宣传片/html-v3/template.html');
const jsPath = resolve(proj, '宣传片/html-v3/timeline.js');
const outPath = resolve(proj, '宣传片/html-v3/顺手-宣传片-v3.html');
const tmp = resolve(proj, '宣传片/html-v3/assets-src');

const enc = (p, mime) => `data:${mime};base64,` + readFileSync(p).toString('base64');
const A = {
  logo: enc(`${tmp}/logo.png`, 'image/png'),
  avatar: enc(`${tmp}/avatar.png`, 'image/png'),
  wechat: enc(`${tmp}/support-wechat.png`, 'image/png'),
  alipay: enc(`${tmp}/support-alipay.png`, 'image/png'),
};
// 零泉动图 sprite：横向 sheet，224px/帧；从 PNG IHDR 读宽算帧数
const spriteDir = resolve(tmp, 'sprites');
const SPRITES = {};
for (const f of readdirSync(spriteDir).filter(f => /^s-\d+\.png$/.test(f))) {
  const buf = readFileSync(resolve(spriteDir, f));
  const width = buf.readUInt32BE(16); // IHDR width @ byte16
  const name = f.slice(2, -4);        // s-104.png -> 104
  SPRITES[name] = { uri: `data:image/png;base64,${buf.toString('base64')}`, frames: Math.round(width / 224) };
}
for (const k of Object.keys(A)) {
  if (!A[k].startsWith('data:')) throw new Error(`资产 ${k} 编码失败`);
}

const tpl = readFileSync(tplPath, 'utf8');
const js = readFileSync(jsPath, 'utf8');
// 函数式 replace，避免替换串里的 $ 模式被解释
const html = tpl
  .replace('{{ASSETS_JSON}}', () => JSON.stringify({ ...A, SPRITES }))
  .replace('{{TIMELINE_JS}}', () => js);
writeFileSync(outPath, html);
console.log(`已生成 ${outPath} (${(html.length / 1024 / 1024).toFixed(2)} MB)`);

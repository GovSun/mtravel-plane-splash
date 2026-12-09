// Storyboard: freezes the splash at given moments (web build, ?t=&ready=) and saves a contact sheet.
// node tool/storyboard.mjs [baseUrl] [outDir]   (needs playwright-core and its Chromium)
import fs from 'node:fs';
import path from 'node:path';

import { chromium, launchOptions } from './playwright.mjs';

const base = process.argv[2] ?? 'http://127.0.0.1:5195/';
const extra = process.env.QUERY ? `&${process.env.QUERY}` : ''; // extra query parameters, e.g. QUERY=ready=0.4
const out = process.argv[3] ?? 'build/storyboard';
fs.mkdirSync(out, { recursive: true });

// [label, t, ready]: data ready at 2.0 s. The plane flies off from 2.0 s (behind the frame
// by 2.79 s), the brand dissolves 2.1 → 2.78 s, the splash fades 2.82 → 3.32 s. SHOTS='label,t,ready;…' (no commas in labels).
const shots = (process.env.SHOTS ?? '').trim()
  ? process.env.SHOTS.split(';').map((s) => s.split(','))
  : [
      ['00 кадр 0 = launch screen', 0, ''],
      ['01 парит 1 с', 1, ''],
      ['02 парит 1.95 с', 1.95, ''],
      ['03 готово +0.2 с', 2.2, 2.0],
      ['04 улетает +0.45 с', 2.45, 2.0],
      ['05 улетает +0.65 с', 2.65, 2.0],
      ['06 за рамой +0.8 с', 2.8, 2.0],
      ['07 тает +0.95 с', 2.95, 2.0],
      ['08 тает +1.07 с', 3.07, 2.0],
      ['09 тает +1.2 с', 3.2, 2.0],
      ['10 главная +1.35 с', 3.35, 2.0],
    ];

const browser = await chromium.launch(launchOptions);
const files = [];
for (const [label, t, ready] of shots) {
  // A fresh page per shot: reusing one page sometimes captured a stale app state.
  const page = await browser.newPage({ viewport: { width: 393, height: 852 }, deviceScaleFactor: Number(process.env.DPR ?? 2) });
  const url = `${base}?panel=0&t=${t}${ready !== '' ? `&ready=${ready}` : ''}${extra}`;
  await page.goto(url);
  await page.waitForSelector('flutter-view canvas, flt-glass-pane, flutter-view', { timeout: 20000 });
  await page.waitForTimeout(1800);
  const file = path.join(out, `${label.replace(/[^\wа-яё,% .-]/gi, '_')}.png`);
  await page.screenshot({ path: file });
  files.push(file);
  await page.close();
  console.log('shot', label);
}
await browser.close();
console.log(JSON.stringify(files));

// Playwright for the Node tools (storyboard, launch image, brand image): from $PLAYWRIGHT_CORE, the
// project's own node_modules (npm i -D playwright-core), or a sibling checkout of webview-search-loading.
// Chromium: $CHROMIUM, the cached build these tools were made with, or Playwright's own default.
import fs from 'node:fs';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const candidates = [
  process.env.PLAYWRIGHT_CORE,
  'playwright-core',
  new URL('../../webview-search-loading/node_modules/playwright-core', import.meta.url).pathname,
];
let pw;
for (const p of candidates) {
  if (!p) continue;
  try {
    pw = require(p);
    break;
  } catch {
    // try the next one
  }
}
if (!pw) throw new Error('playwright-core not found: npm i -D playwright-core, or set PLAYWRIGHT_CORE');

export const { chromium } = pw;

const cached = `${process.env.HOME}/Library/Caches/ms-playwright/chromium-1148/chrome-mac/Chromium.app/Contents/MacOS/Chromium`;
const exe = process.env.CHROMIUM ?? (fs.existsSync(cached) ? cached : undefined);
/** Options for chromium.launch(). */
export const launchOptions = exe ? { executablePath: exe } : {};

// Renders the splash brand from the Figma SVGs in art/brand/, one transparent picture per mark,
// each at 4× its rect in SplashSpec.brand: «mtravel» (mtravel-logo 199:19707) at the top and
// «Разработано M DIGITAL» (Created by 199:19677) under the window, placed where Figma «Для Mbank»
// 199:19673 has them.
// node tool/brand_image.mjs
//
// The SVGs are Figma's exports with the two fills Figma puts under a node (the page's #1E1E1E and
// the frame's white) taken out; the text is outlined, so no font is needed.
import fs from 'node:fs';
import { chromium, launchOptions } from './playwright.mjs';

const scale = 4;
// rect = SplashSpec.brand, points on the 393 × 852 launch canvas. x, y = the Figma position of the
// exported node (frame coordinates); each SVG's size is its node's, rounded up, with the viewBox
// at the node's origin.
const marks = [
  {
    file: 'art/brand/logo.svg',
    x: 115.17606353759766,
    y: 116,
    out: 'assets/splash/brand_logo.png',
    rect: { left: 115, top: 116, width: 164, height: 32 },
  },
  {
    file: 'art/brand/created.svg',
    x: 113.796875,
    y: 704,
    out: 'assets/splash/brand_created_by.png',
    rect: { left: 113.5, top: 704, width: 167, height: 24 },
  },
];

const browser = await chromium.launch(launchOptions);
for (const { file, x, y, out, rect } of marks) {
  const svg = fs.readFileSync(file, 'utf8');
  const html = `<!DOCTYPE html><html><head><style>html,body{margin:0;background:transparent}</style></head>
<body><div style="position:relative;width:${rect.width}px;height:${rect.height}px">
<div style="position:absolute;left:${x - rect.left}px;top:${y - rect.top}px;line-height:0">${svg}</div>
</div></body></html>`;
  const page = await browser.newPage({ viewport: { width: Math.ceil(rect.width), height: Math.ceil(rect.height) }, deviceScaleFactor: scale });
  await page.setContent(html);
  await page.screenshot({ path: out, omitBackground: true, clip: { x: 0, y: 0, width: rect.width, height: rect.height } });
  await page.close();
  console.log(`${out}: ${rect.width * scale} × ${rect.height * scale}`);
}
await browser.close();

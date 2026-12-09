// Renders frame 0 of the splash (the cabin, the brand) as the native launch image: 1179 × 2556 (@3x)
// and 786 × 1704 (@2x). node tool/launch_image.mjs [baseUrl]
import { chromium, launchOptions } from './playwright.mjs';
const base = process.argv[2] ?? 'http://127.0.0.1:5195/';
const browser = await chromium.launch(launchOptions);
const dir = 'ios/Runner/Assets.xcassets/LaunchImage.imageset';
for (const [scale, name] of [[1, 'LaunchImage.png'], [2, 'LaunchImage@2x.png'], [3, 'LaunchImage@3x.png']]) {
  const page = await browser.newPage({ viewport: { width: 393, height: 852 }, deviceScaleFactor: scale });
  await page.goto(`${base}?panel=0&t=0${process.env.QUERY ? `&${process.env.QUERY}` : ''}`); // QUERY: extra query parameters
  await page.waitForSelector('flutter-view', { timeout: 20000 });
  await page.waitForTimeout(1800);
  await page.screenshot({ path: `${dir}/${name}` });
  await page.close();
  console.log(name);
}
await browser.close();

// Rebuild the fixed-size icons from the same vector used on the web and in the app.
import { chromium } from 'playwright';
import { readFileSync } from 'node:fs';

const svg = readFileSync(new URL('../public/nib.svg', import.meta.url), 'utf8');
const browser = await chromium.launch();
try {
  const page = await browser.newPage();
  await page.setContent('<style>body{margin:0}svg{width:100%;height:100%;display:block}</style>' + svg);
  for (const size of [192, 512, 1024]) {
    await page.setViewportSize({width: size, height: size});
    const path = size === 1024
      ? 'ios/MilesWrite/Assets.xcassets/AppIcon.appiconset/AppIcon.png'
      : `public/goodnotebility-${size}.png`;
    await page.screenshot({path});
  }
} finally {
  await browser.close();
}

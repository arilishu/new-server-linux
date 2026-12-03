// Loads each URL in Chromium (Playwright) and lists the console errors that
// tend to show up when hardening headers: CSP, Permissions-Policy, framing and
// MIME (with nosniff, a JS served as text/plain or with a 404 won't execute).
// curl sees none of this: it has to be tested in a browser.
//
// Setup (once, in a tools folder outside the repo):
//   mkdir -p ~/tools && cd ~/tools && npm i playwright && npx playwright install --with-deps chromium
// Usage:
//   NODE_PATH=~/tools/node_modules node browser-check.js https://a.com/ https://b.com/login
const { chromium } = require('playwright');
const PATTERN = /security policy|permissions policy|frame-ancestors|X-Frame-Options|Refused|blocked|MIME type/i;

(async () => {
  const browser = await chromium.launch();
  let bad = 0;
  for (const url of process.argv.slice(2)) {
    const page = await browser.newPage();
    const errs = new Set();
    page.on('console', m => { if (PATTERN.test(m.text())) errs.add(m.text().slice(0, 220)); });
    page.on('pageerror', e => errs.add('pageerror: ' + String(e).slice(0, 160)));
    let status = '?';
    try {
      const r = await page.goto(url, { waitUntil: 'networkidle', timeout: 45000 });
      status = r ? r.status() : '?';
    } catch (e) { status = 'ERR ' + e.message.slice(0, 80); }
    if (errs.size) bad++;
    console.log(`${status} ${url}${errs.size ? '\n   ' + [...errs].join('\n   ') : '  ✓'}`);
    await page.close();
  }
  await browser.close();
  process.exit(bad ? 1 : 0);
})();

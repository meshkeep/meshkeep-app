// Headless-browser smoke test of a Flutter web build that contains the Rust
// core as WebAssembly (meshkeep-spec#81). Serves the build with a plain static
// server under the given base path, under the Content-Security-Policy of the
// web console (docs/web-console.md in meshkeep-spec), opens it in Chromium and
// reads window.__mkSmoke, which lib/meshkeep/web/smoke_main.dart sets.
//
// Fails on: a failed check, a request to another origin, a CSP violation, an
// uncaught page error.
//
//   node web-smoke.cjs <build/web dir> [base path, default /] [reload]
//
// With "reload" the page is loaded a second time in the same browser profile
// and both results must pass (the vault test: create, reload, unlock).
//
// Needs playwright-core on NODE_PATH. Chrome: CHROME_BIN, else the "chrome"
// channel.

const http = require('http');
const fs = require('fs');
const path = require('path');
const { chromium } = require('playwright-core');

const CSP = [
  "default-src 'self'",
  "script-src 'self' 'wasm-unsafe-eval'",
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data: blob:",
  "connect-src 'self'",
  "object-src 'none'",
  "base-uri 'self'",
].join('; ');

const TYPES = {
  '.html': 'text/html',
  '.js': 'text/javascript',
  '.mjs': 'text/javascript',
  '.wasm': 'application/wasm',
  '.json': 'application/json',
  '.png': 'image/png',
  '.css': 'text/css',
  '.otf': 'font/otf',
  '.ttf': 'font/ttf',
  '.ico': 'image/x-icon',
  '.svg': 'image/svg+xml',
};

function serve(root, base) {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      let p = decodeURIComponent(new URL(req.url, 'http://x').pathname);
      if (!p.startsWith(base)) {
        res.writeHead(404).end();
        return;
      }
      p = p.slice(base.length);
      if (p === '' || p.endsWith('/')) p += 'index.html';
      const file = path.join(root, path.normalize(p));
      if (!file.startsWith(root) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) {
        res.writeHead(404).end();
        return;
      }
      res.writeHead(200, {
        'Content-Type': TYPES[path.extname(file)] || 'application/octet-stream',
        'Content-Security-Policy': CSP,
      });
      fs.createReadStream(file).pipe(res);
    });
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}

async function main() {
  const root = path.resolve(process.argv[2] || '');
  const base = process.argv[3] || '/';
  if (!fs.existsSync(path.join(root, 'index.html'))) throw new Error(`no index.html in ${root}`);
  for (const f of ['pkg/meshkeep_bridge.js', 'pkg/meshkeep_bridge_bg.wasm']) {
    if (!fs.existsSync(path.join(root, f))) throw new Error(`${f} is not in the build`);
  }

  const server = await serve(root, base);
  const origin = `http://127.0.0.1:${server.address().port}`;
  const launch = process.env.CHROME_BIN
    ? { executablePath: process.env.CHROME_BIN }
    : { channel: 'chrome' };
  const browser = await chromium.launch({ ...launch, headless: true, args: ['--no-sandbox'] });
  const problems = [];
  let result = null;
  try {
    const page = await (await browser.newContext()).newPage();
    await page.addInitScript(() => {
      window.__csp = [];
      document.addEventListener('securitypolicyviolation', (e) =>
        window.__csp.push(`${e.violatedDirective} ${e.blockedURI}`),
      );
    });
    const seen = new Set();
    page.on('request', (r) => {
      const u = r.url();
      if (u.startsWith('data:') || u.startsWith('blob:')) return;
      seen.add(u);
      if (new URL(u).origin !== origin) problems.push(`request to another origin: ${u}`);
    });
    const log = [];
    page.on('console', (m) => {
      log.push(`console ${m.type()}: ${m.text()}`);
      if (m.type() === 'error' && /Content[- ]Security[- ]Policy|Refused to/i.test(m.text())) {
        problems.push(`CSP console error: ${m.text()}`);
      }
    });
    page.on('pageerror', (e) => problems.push(`page error: ${e.message}`));
    page.on('requestfailed', (r) => log.push(`request failed: ${r.url()} ${r.failure() && r.failure().errorText}`));
    page.on('response', (r) => {
      if (r.status() >= 400) log.push(`status ${r.status()}: ${r.url()}`);
    });

    await page.goto(`${origin}${base}`);
    try {
      await page.waitForFunction(() => window.__mkSmoke !== undefined, null, { timeout: 90000 });
    } catch (e) {
      console.error(log.join('\n'));
      console.error((await page.evaluate(() => window.__csp)).join('\n'));
      throw e;
    }
    result = JSON.parse(await page.evaluate(() => window.__mkSmoke));
    if (process.argv[4] === 'reload') {
      await page.reload();
      await page.waitForFunction(() => window.__mkSmoke !== undefined, null, { timeout: 90000 });
      const second = JSON.parse(await page.evaluate(() => window.__mkSmoke));
      result = { first: result, second, ok: !!(result.ok && second.ok) };
    }
    for (const v of await page.evaluate(() => window.__csp)) problems.push(`CSP violation: ${v}`);
    console.log(`requests: ${seen.size}, all to ${origin}`);
  } finally {
    await browser.close();
    server.close();
  }

  console.log(JSON.stringify(result, null, 2));
  if (!result || !result.ok) problems.push('a smoke check failed');
  if (problems.length) {
    console.error(problems.join('\n'));
    process.exit(1);
  }
  console.log('web smoke: ok');
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});

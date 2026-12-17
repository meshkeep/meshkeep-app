// Headless-browser smoke test of a Flutter web build that contains the Rust
// core as WebAssembly (meshkeep-spec#81). Serves the build with a plain static
// server under the given base path, under the Content-Security-Policy of the
// web console (docs/web-console.md in meshkeep-spec), opens it in Chromium and
// reads window.__mkSmoke, which lib/meshkeep/web/smoke_main.dart sets.
//
// Fails on: a failed check, a request to another origin, a CSP violation, an
// uncaught page error.
//
//   node web-smoke.cjs <build/web dir> [base path, default /] [reload|console]
//
// With "reload" the page is loaded a second time in the same browser profile
// and both results must pass (the vault test: create, reload, unlock).
//
// With "console" the target is the console build itself (MESHKEEP_CONSOLE):
// the server sends no policy header, so the one in index.html is what is
// tested. The test sets the console passphrase, checks that the Organiser
// section and the version footer render, that a service worker scoped to the
// base path holds the build, that a fallback font is cached on first use (and
// none is precached), and that the console reopens offline.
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

function serve(root, base, sendPolicy) {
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
        ...(sendPolicy ? { 'Content-Security-Policy': CSP } : {}),
      });
      fs.createReadStream(file).pipe(res);
    });
    server.listen(0, '127.0.0.1', () => resolve(server));
  });
}

// Flutter draws to a canvas; its semantics tree is the readable page. The
// placeholder is clicked from script, as Flutter's own web tests do.
function shows(page, text) {
  return page.waitForFunction(
    (t) => [...document.querySelectorAll('flt-semantics')].some(
      (e) => (e.getAttribute('aria-label') || '').includes(t) || (e.textContent || '').includes(t),
    ),
    text,
    { timeout: 90000 },
  );
}

function fallbackFonts(root) {
  const out = [];
  const walk = (dir, rel) => {
    if (!fs.existsSync(dir)) return;
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      const r = rel ? `${rel}/${e.name}` : e.name;
      if (e.isDirectory()) walk(path.join(dir, e.name), r);
      else if (/\.(woff2?|ttf|otf)$/i.test(e.name)) out.push(r);
    }
  };
  walk(path.join(root, 'fallback-fonts'), '');
  return out.sort();
}

async function consoleChecks(page, origin, base, log, fonts) {
  const out = {};
  const check = async (name, fn) => {
    try {
      out[name] = !!(await fn());
    } catch (e) {
      out[name] = false;
      log.push(`${name}: ${e.message}`);
      log.push('semantics: ' + (await page.evaluate(() => [...document.querySelectorAll('flt-semantics')].map((e) => e.getAttribute('aria-label') || e.textContent).filter(Boolean).join(' | ')).catch(() => 'n/a')));
    }
  };
  await page.waitForSelector('flt-semantics-placeholder', { state: 'attached', timeout: 90000 });
  await page.evaluate(() => document.querySelector('flt-semantics-placeholder').click());
  await check('passphrase screen', async () => { await shows(page, 'Console passphrase'); return true; });
  const pass = 'console smoke passphrase';
  await check('set passphrase', async () => {
    // Typing into the semantics inputs can drop or repeat a key while the page rebuilds: retype until both hold the passphrase.
    const typeInto = async (nth) => {
      // Empty the field with Backspace (select-all does not reach Flutter's text state), then type.
      await page.locator('input').nth(nth).focus();
      await page.keyboard.press('End');
      for (let k = 0; k < 140; k++) await page.keyboard.press('Backspace');
      await page.keyboard.type(pass, { delay: 40 });
    };
    for (let i = 0; ; i++) {
      await typeInto(0);
      await typeInto(1);
      const lens = await page.evaluate(() => [...document.querySelectorAll('input')].map((e) => e.value.length));
      log.push('inputs: ' + lens.join(' '));
      if (lens.length === 2 && lens.every((n) => n === pass.length)) break;
      if (i >= 3) throw new Error('the passphrase did not go in');
    }
    await page.getByRole('button', { name: 'Set passphrase' }).click({ timeout: 20000 });
    return true;
  });
  await check('organiser section', async () => { await shows(page, 'No events yet.'); return true; });
  await check('footer shows app and core version', async () => {
    await shows(page, 'Meshkeep');
    return page.waitForFunction(
      () => [...document.querySelectorAll('flt-semantics')].some(
        (e) => /Meshkeep \S+ \| meshkeep-core [0-9a-f]{7}/.test((e.getAttribute('aria-label') || '') + (e.textContent || '')),
      ),
      null,
      { timeout: 30000 },
    );
  });
  await check('service worker scoped to the base path', async () => {
    const scope = await page.evaluate(async () => {
      const r = await Promise.race([
        navigator.serviceWorker.ready,
        new Promise((res) => setTimeout(() => res(null), 60000)),
      ]);
      return r ? r.scope : 'none';
    });
    log.push('service worker scope: ' + scope);
    return scope === `${origin}${base}`;
  });
  await check('fallback font cached on first use', async () => {
    if (!fonts.length) throw new Error('no fallback font in the build');
    const r = await page.evaluate(async (fonts) => {
      const reg = await Promise.race([
        navigator.serviceWorker.ready,
        new Promise((res) => setTimeout(() => res(null), 60000)),
      ]);
      if (!reg) return 'no service worker';
      if (!navigator.serviceWorker.controller) {
        await Promise.race([
          new Promise((res) => navigator.serviceWorker.addEventListener('controllerchange', res, { once: true })),
          new Promise((res) => setTimeout(res, 10000)),
        ]);
      }
      if (!navigator.serviceWorker.controller) return 'page not controlled by the service worker';
      const paths = async () => {
        const out = [];
        for (const k of await caches.keys()) {
          if (!k.startsWith('mk-console-')) continue;
          const c = await caches.open(k);
          for (const req of await c.keys()) out.push(new URL(req.url).pathname);
        }
        return out;
      };
      const before = await paths();
      const font = fonts
        .map((f) => new URL('fallback-fonts/' + f, reg.scope).pathname)
        .find((p) => !before.includes(p));
      if (!font) return 'every fallback font was already cached';
      const res = await fetch(font);
      if (!res.ok) return `font fetch returned ${res.status}`;
      await res.arrayBuffer();
      const after = await paths();
      return after.includes(font) ? 'ok' : 'font was not cached on first use';
    }, fonts);
    log.push('fallback font cache: ' + r);
    return r === 'ok';
  });
  await check('reopens offline', async () => {
    await page.context().setOffline(true);
    await page.reload();
    await page.waitForSelector('flt-semantics-placeholder', { state: 'attached', timeout: 90000 });
    await page.evaluate(() => document.querySelector('flt-semantics-placeholder').click());
    await shows(page, 'Unlock');
    return true;
  });
  out.ok = Object.values(out).every((v) => v === true);
  return out;
}

async function main() {
  const root = path.resolve(process.argv[2] || '');
  const base = process.argv[3] || '/';
  if (!fs.existsSync(path.join(root, 'index.html'))) throw new Error(`no index.html in ${root}`);
  for (const f of ['pkg/meshkeep_bridge.js', 'pkg/meshkeep_bridge_bg.wasm']) {
    if (!fs.existsSync(path.join(root, f))) throw new Error(`${f} is not in the build`);
  }

  const mode = process.argv[4];
  const consoleMode = mode === 'console';
  if (consoleMode && !fs.readFileSync(path.join(root, 'index.html'), 'utf8').includes(CSP)) {
    throw new Error('index.html does not carry the console Content-Security-Policy');
  }
  const fonts = consoleMode ? fallbackFonts(root) : [];
  if (consoleMode) {
    const files = JSON.parse(fs.readFileSync(path.join(root, 'console_files.json'), 'utf8'));
    if (files.some((f) => f.startsWith('fallback-fonts/'))) {
      throw new Error('console_files.json precaches fallback fonts');
    }
  }
  const server = await serve(root, base, !consoleMode);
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
    if (consoleMode) {
      result = await consoleChecks(page, origin, base, log, fonts);
      for (const v of await page.evaluate(() => window.__csp)) problems.push(`CSP violation: ${v}`);
      console.log(`requests: ${seen.size}, all to ${origin}`);
      console.log(JSON.stringify(result, null, 2));
      if (!result.ok) problems.push('a console check failed');
      if (problems.length) {
        console.error(log.join('\n'));
        console.error(problems.join('\n'));
        process.exit(1);
      }
      console.log('console smoke: ok');
      return;
    }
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

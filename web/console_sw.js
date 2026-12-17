// Meshkeep: the web console's service worker. It keeps the build's shell in a
// cache so the console opens without internet once loaded, and caches each
// fallback font the first time the app uses it (meshkeep-spec docs/web-console.md,
// Hosting). Scope is the console's own folder. scripts/meshkeep/console-sw-manifest.sh
// writes console_files.json next to this file and replaces VERSION after the build,
// so a new build is a new worker and a new cache.
const VERSION = '__CONSOLE_VERSION__';
const CACHE = 'mk-console-' + VERSION;
const FONTS = new URL('fallback-fonts/', self.location.href).pathname;

self.addEventListener('install', (event) => {
  event.waitUntil((async () => {
    const list = await (await fetch('console_files.json', { cache: 'no-store' })).json();
    const cache = await caches.open(CACHE);
    await cache.addAll(['./', ...list].map((f) => new Request(f, { cache: 'reload' })));
    await self.skipWaiting();
  })());
});

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const k of await caches.keys()) {
      if (k.startsWith('mk-console-') && k !== CACHE) await caches.delete(k);
    }
    await self.clients.claim();
  })());
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET' || new URL(req.url).origin !== self.location.origin) return;
  event.respondWith((async () => {
    const hit = await caches.match(req, { ignoreSearch: true });
    if (hit) return hit;
    const res = await fetch(req);
    if (res.status === 200 && new URL(req.url).pathname.startsWith(FONTS)) {
      const copy = res.clone();
      await caches.open(CACHE).then((c) => c.put(req, copy)).catch(() => {});
    }
    return res;
  })());
});

// Meshkeep: the web console's service worker. It keeps the build in a cache so the
// console opens without internet once loaded (meshkeep-spec docs/web-console.md,
// Hosting). Scope is the console's own folder. The build installs it as
// flutter_service_worker.js, the file Flutter's bootstrap registers. scripts/meshkeep/console-sw-manifest.sh
// writes console_files.json next to this file and replaces VERSION after the build,
// so a new build is a new worker and a new cache.
const VERSION = '__CONSOLE_VERSION__';
const CACHE = 'mk-console-' + VERSION;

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
    return hit || fetch(req);
  })());
});

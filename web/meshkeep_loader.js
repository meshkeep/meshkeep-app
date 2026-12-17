// Meshkeep: removes the loading screen shortly after Flutter's first frame.
// The first frame can reach the screen shortly after this event, so the
// loader, already under Flutter's view, goes a little later.
window.addEventListener('flutter-first-frame', function () {
  setTimeout(function () { document.getElementById('loader').remove(); }, 2000);
}, { once: true });

// The console build (served under /console/) keeps itself in a cache for offline use.
if ('serviceWorker' in navigator && location.pathname.indexOf('/console/') === 0) {
  window.addEventListener('load', function () {
    navigator.serviceWorker.register('console_sw.js').catch(function () {});
  });
}

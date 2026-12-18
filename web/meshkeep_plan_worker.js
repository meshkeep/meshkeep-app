// Meshkeep: seals and opens .mkplan files in a web worker, off the page's
// main thread. Served from our own origin: the console CSP allows this worker
// script, its importScripts of pkg/meshkeep_bridge.js, and WebAssembly
// compilation ('wasm-unsafe-eval').
'use strict';

let ready = null;

function load() {
  if (ready === null) {
    importScripts('pkg/meshkeep_bridge.js');
    ready = globalThis.wasm_bindgen({
      module_or_path: 'pkg/meshkeep_bridge_bg.wasm',
    });
  }
  return ready;
}

self.onmessage = async (event) => {
  const { op, passphrase } = event.data;
  try {
    await load();
  } catch (e) {
    self.postMessage({ ok: false, code: 'Worker' });
    return;
  }
  try {
    const out = op === 'seal'
      ? globalThis.wasm_bindgen.plan_worker_seal(event.data.plaintext, passphrase)
      : globalThis.wasm_bindgen.plan_worker_open(event.data.file, passphrase);
    self.postMessage({ ok: true, data: out }, [out.buffer]);
  } catch (e) {
    let code = 'Failed';
    if (typeof e === 'string') code = e;
    else if (e && e.message) code = String(e.message);
    self.postMessage({ ok: false, code });
  }
};

//! Raw WebAssembly exports for the web worker that seals and opens plan
//! files off the page's main thread. The app's bridge calls go through Dart;
//! the worker has no Dart runtime, so these take plain byte arrays and return
//! plain byte arrays (or a JsError carrying the core's error code).

use flutter_rust_bridge::for_generated::wasm_bindgen;
use flutter_rust_bridge::for_generated::wasm_bindgen::prelude::*;

use crate::api::error::MkError;
use crate::api::rng::MkRng;
use crate::api::seal::{open_plan, seal_plan};

fn code(e: MkError) -> JsError {
    JsError::new(&e.code)
}

/// Seals `plaintext` as a plan file under `passphrase` (see `seal_plan`).
#[wasm_bindgen]
pub fn plan_worker_seal(plaintext: Vec<u8>, passphrase: String) -> Result<Vec<u8>, JsError> {
    let mut rng = MkRng::os();
    seal_plan(plaintext, passphrase, &mut rng).map_err(code)
}

/// Opens a plan file (see `open_plan`).
#[wasm_bindgen]
pub fn plan_worker_open(file: Vec<u8>, passphrase: String) -> Result<Vec<u8>, JsError> {
    open_plan(file, passphrase).map_err(code)
}

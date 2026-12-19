//! Meshkeep core for the app, through flutter_rust_bridge.
//!
//! A thin mapping of meshkeep-core onto owned, bridge-friendly types: no
//! protocol logic and no decisions live here. Every call that needs the time
//! takes it as arguments (`mono_ms`, `unix_s`); nothing reads a clock.
//! Randomness comes from a [`api::rng::MkRng`] the caller makes: the
//! operating system's CSPRNG in the app, a fixed seed in tests.

pub mod api;
mod convert;
mod durable;
mod frb_generated;
#[cfg(target_family = "wasm")]
mod plan_worker;
mod test_journal;

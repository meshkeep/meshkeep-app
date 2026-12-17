//! Sealed plan files (`MKPL`): the organiser's export and import.

use flutter_rust_bridge::frb;
use meshkeep_core::seal::{self, SealError};
use zeroize::Zeroize;

use crate::api::error::MkError;
use crate::api::rng::MkRng;

impl From<SealError> for MkError {
    fn from(e: SealError) -> Self {
        let code = match e {
            SealError::BadPassphraseLength => "BadPassphraseLength",
            SealError::BadIterations => "BadIterations",
            SealError::NotASealedFile => "NotASealedFile",
            SealError::Failed => "SealFailed",
        };
        MkError {
            code: code.into(),
            detail: String::new(),
        }
    }
}

pub(crate) fn seal_with(
    mut plaintext: Vec<u8>,
    mut passphrase: String,
    iterations: u32,
    rng: &mut MkRng,
) -> Result<Vec<u8>, MkError> {
    let out = seal::seal(&plaintext, &passphrase, iterations, rng);
    plaintext.zeroize();
    passphrase.zeroize();
    Ok(out?)
}

/// Seals `plaintext` as a plan file under `passphrase` (8 to 128 bytes after
/// NFC normalisation), at the core's iteration count. The passphrase and the
/// plaintext are zeroed here after use.
#[frb(sync)]
pub fn seal_plan(
    plaintext: Vec<u8>,
    passphrase: String,
    rng: &mut MkRng,
) -> Result<Vec<u8>, MkError> {
    seal_with(plaintext, passphrase, seal::SEAL_ITERATIONS, rng)
}

/// Opens a plan file. A wrong passphrase and a damaged file are one error
/// (`SealFailed`); a file that is not a sealed plan is `NotASealedFile`.
#[frb(sync)]
pub fn open_plan(file: Vec<u8>, mut passphrase: String) -> Result<Vec<u8>, MkError> {
    let out = seal::open(&file, &passphrase);
    passphrase.zeroize();
    Ok(out?)
}

fn data_key(mut key: Vec<u8>) -> Result<[u8; 32], MkError> {
    let out = <[u8; 32]>::try_from(key.as_slice()).map_err(|_| MkError {
        code: "BadKeyLength".into(),
        detail: String::new(),
    });
    key.zeroize();
    out
}

/// Seals `plaintext` as a stored record (`MKSK`) under a 32-byte data key,
/// with a fresh nonce from `rng`. The key is zeroed here after use.
#[frb(sync)]
pub fn seal_with_key(
    plaintext: Vec<u8>,
    key: Vec<u8>,
    rng: &mut MkRng,
) -> Result<Vec<u8>, MkError> {
    let mut k = data_key(key)?;
    let out = seal::seal_with_key(&plaintext, &k, rng);
    k.zeroize();
    Ok(out)
}

/// Opens a stored record. A wrong key and a damaged record are one error
/// (`SealFailed`).
#[frb(sync)]
pub fn open_with_key(sealed: Vec<u8>, key: Vec<u8>) -> Result<Vec<u8>, MkError> {
    let mut k = data_key(key)?;
    let out = seal::open_with_key(&sealed, &k);
    k.zeroize();
    Ok(out?)
}

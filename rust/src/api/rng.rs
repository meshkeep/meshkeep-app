//! The random source passed to the core.

use flutter_rust_bridge::frb;
use rand_chacha::rand_core::SeedableRng;
use rand_chacha::ChaCha20Rng;
use rand_core::{CryptoRng, OsRng, RngCore};

enum Source {
    Os,
    Seeded(Box<ChaCha20Rng>),
}

/// Where keys, nonces, IDs and jitter come from.
#[frb(opaque)]
pub struct MkRng {
    source: Source,
}

impl MkRng {
    /// The operating system's CSPRNG. Use this in the app.
    #[frb(sync)]
    pub fn os() -> MkRng {
        MkRng { source: Source::Os }
    }

    /// A ChaCha20 stream from a fixed seed. For tests only: the same seed
    /// gives the same values.
    #[frb(sync)]
    pub fn seeded(seed: u64) -> MkRng {
        MkRng {
            source: Source::Seeded(Box::new(ChaCha20Rng::seed_from_u64(seed))),
        }
    }
}

impl RngCore for MkRng {
    fn next_u32(&mut self) -> u32 {
        match &mut self.source {
            Source::Os => OsRng.next_u32(),
            Source::Seeded(r) => r.next_u32(),
        }
    }

    fn next_u64(&mut self) -> u64 {
        match &mut self.source {
            Source::Os => OsRng.next_u64(),
            Source::Seeded(r) => r.next_u64(),
        }
    }

    fn fill_bytes(&mut self, dest: &mut [u8]) {
        match &mut self.source {
            Source::Os => OsRng.fill_bytes(dest),
            Source::Seeded(r) => r.fill_bytes(dest),
        }
    }

    fn try_fill_bytes(&mut self, dest: &mut [u8]) -> Result<(), rand_core::Error> {
        match &mut self.source {
            Source::Os => OsRng.try_fill_bytes(dest),
            Source::Seeded(r) => r.try_fill_bytes(dest),
        }
    }
}

impl CryptoRng for MkRng {}

//! Records (wire format section 3) and the channel packet that carries one
//! (section 2): build, seal, open.

use flutter_rust_bridge::frb;
use meshkeep_core::record::{
    self as core_record, Content, InviteUpdate as CoreUpdate, Opened as CoreOpened, RecordHeader,
};

use meshkeep_core::fec::coded::{LongAssembler, LONG_T};
use meshkeep_core::keys::{ChannelSecret, MemberKeys};
use meshkeep_core::message::MessageId as CoreMessageId;

use crate::api::error::MkError;
use crate::api::keys::ChannelKeys;
use crate::api::types::MessageId;
use crate::convert::{depot_ids, fixed, id_to};

/// Bytes 0-15 of any record.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecordHeaderFields {
    pub version: u8,
    pub kind: u8,
    pub attempt: u8,
    /// 4 bytes.
    pub sender_prefix: Vec<u8>,
    pub sender_epoch: u16,
    pub sequence: u32,
    /// The sender's clock, Unix seconds, display only.
    pub timestamp: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ContentKind {
    /// Kind 1: UTF-8 text.
    Text,
    /// Kind 2: one encoding symbol of a long message.
    Coded,
    /// Kind 3: a new invite version, without the secret.
    InviteUpdate,
}

/// What a readable record carries. Only the fields of `kind` are used.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecordContent {
    pub kind: ContentKind,
    /// Text.
    pub text: String,
    /// InviteUpdate.
    pub invite_version: u16,
    pub valid_until: u32,
    /// InviteUpdate: depot IDs, 4 bytes each.
    pub depots: Vec<Vec<u8>>,
    /// Coded: object length in bytes.
    pub coded_length: u16,
    /// Coded: encoding symbol ID.
    pub esi: u8,
    /// Coded: object digest, 8 bytes.
    pub coded_digest: Vec<u8>,
    /// Coded: the decrypted symbol.
    pub symbol: Vec<u8>,
}

impl RecordContent {
    /// Text content.
    #[frb(sync)]
    pub fn of_text(text: String) -> RecordContent {
        RecordContent {
            kind: ContentKind::Text,
            text,
            invite_version: 0,
            valid_until: 0,
            depots: Vec::new(),
            coded_length: 0,
            esi: 0,
            coded_digest: Vec::new(),
            symbol: Vec::new(),
        }
    }
}

/// The result of opening a record.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OpenedRecord {
    pub header: RecordHeaderFields,
    /// False for a version or kind this code cannot read: only the header
    /// is known, for gap detection.
    pub readable: bool,
    /// Set when readable.
    pub content: Option<RecordContent>,
    /// The tag (8 bytes) when readable.
    pub tag: Option<Vec<u8>>,
    /// The message identity: the tag for text and invite updates, the
    /// object digest for coded symbols. None when unreadable.
    pub id: Option<MessageId>,
}

fn header_from(h: &RecordHeaderFields) -> Result<RecordHeader, MkError> {
    Ok(RecordHeader {
        version: h.version,
        kind: h.kind,
        attempt: h.attempt,
        sender_prefix: fixed(&h.sender_prefix, "sender prefix must be 4 bytes")?,
        sender_epoch: h.sender_epoch,
        sequence: h.sequence,
        timestamp: h.timestamp,
    })
}

fn header_to(h: &RecordHeader) -> RecordHeaderFields {
    RecordHeaderFields {
        version: h.version,
        kind: h.kind,
        attempt: h.attempt,
        sender_prefix: h.sender_prefix.to_vec(),
        sender_epoch: h.sender_epoch,
        sequence: h.sequence,
        timestamp: h.timestamp,
    }
}

fn content_from(c: &RecordContent) -> Result<Content, MkError> {
    Ok(match c.kind {
        ContentKind::Text => Content::Text(
            heapless::String::try_from(c.text.as_str())
                .map_err(|_| MkError::from(meshkeep_core::Error::TooLong))?,
        ),
        ContentKind::InviteUpdate => {
            let mut depots = heapless::Vec::new();
            for d in depot_ids(&c.depots)? {
                depots
                    .push(d)
                    .map_err(|_| MkError::argument("at most 8 depots"))?;
            }
            Content::InviteUpdate(CoreUpdate {
                invite_version: c.invite_version,
                valid_until: c.valid_until,
                depots,
            })
        }
        ContentKind::Coded => Content::Coded {
            f: c.coded_length,
            esi: c.esi,
            digest: fixed(&c.coded_digest, "coded digest must be 8 bytes")?,
            symbol: c
                .symbol
                .as_slice()
                .try_into()
                .map_err(|_| MkError::argument("symbol has the wrong length"))?,
        },
    })
}

fn content_to(c: &Content) -> RecordContent {
    let mut out = RecordContent::of_text(String::new());
    match c {
        Content::Text(t) => out.text = t.as_str().into(),
        Content::InviteUpdate(u) => {
            out.kind = ContentKind::InviteUpdate;
            out.invite_version = u.invite_version;
            out.valid_until = u.valid_until;
            out.depots = u.depots.iter().map(|d| d.0.to_vec()).collect();
        }
        Content::Coded {
            f,
            esi,
            digest,
            symbol,
        } => {
            out.kind = ContentKind::Coded;
            out.coded_length = *f;
            out.esi = *esi;
            out.coded_digest = digest.to_vec();
            out.symbol = symbol.to_vec();
        }
    }
    out
}

pub(crate) fn opened_to(o: &CoreOpened) -> OpenedRecord {
    match o {
        CoreOpened::Known { hdr, content, tag } => {
            let digest = match content {
                Content::Coded { digest, .. } => *digest,
                _ => *tag,
            };
            let id = meshkeep_core::message::MessageId::from_header(hdr, digest);
            OpenedRecord {
                header: header_to(hdr),
                readable: true,
                content: Some(content_to(content)),
                tag: Some(tag.to_vec()),
                id: Some(id_to(&id)),
            }
        }
        CoreOpened::Unreadable { hdr } => OpenedRecord {
            header: header_to(hdr),
            readable: false,
            content: None,
            tag: None,
            id: None,
        },
    }
}

pub(crate) fn opened_from(o: &OpenedRecord) -> Result<CoreOpened, MkError> {
    let hdr = header_from(&o.header)?;
    if !o.readable {
        return Ok(CoreOpened::Unreadable { hdr });
    }
    let content = o
        .content
        .as_ref()
        .ok_or_else(|| MkError::argument("readable record has no content"))?;
    let tag = o
        .tag
        .as_ref()
        .ok_or_else(|| MkError::argument("readable record has no tag"))?;
    Ok(CoreOpened::Known {
        hdr,
        content: content_from(content)?,
        tag: fixed(tag, "tag must be 8 bytes")?,
    })
}

impl ChannelKeys {
    /// Builds a record: header, encrypted body and tag. The header's version
    /// must be 1 and its kind must match the content.
    #[frb(sync)]
    pub fn build_record(
        &self,
        header: RecordHeaderFields,
        content: RecordContent,
    ) -> Result<Vec<u8>, MkError> {
        let rec = core_record::build(&self.keys, &header_from(&header)?, &content_from(&content)?)?;
        Ok(rec.to_vec())
    }

    /// Opens a record, checking its tag before any field is used.
    #[frb(sync)]
    pub fn open_record(&self, record: Vec<u8>) -> Result<OpenedRecord, MkError> {
        Ok(opened_to(&core_record::open(&self.keys, &record)?))
    }

    /// The `GRP_DATA` payload for a record: channel hash, MAC, ciphertext
    /// and admission trailer.
    #[frb(sync)]
    pub fn seal(&self, record: Vec<u8>) -> Result<Vec<u8>, MkError> {
        Ok(meshkeep_core::channel::seal(&self.keys, &record)?.to_vec())
    }

    /// The record inside a `GRP_DATA` payload, its trailer checked. The
    /// outer MAC is not tested (a depot serves it zeroed).
    #[frb(sync)]
    pub fn unseal(&self, payload: Vec<u8>) -> Result<Vec<u8>, MkError> {
        Ok(meshkeep_core::channel::open(&self.keys, &payload)?.to_vec())
    }

    /// Unseals a payload and opens the record in it.
    #[frb(sync)]
    pub fn open_payload(&self, payload: Vec<u8>) -> Result<OpenedRecord, MkError> {
        let rec = meshkeep_core::channel::open(&self.keys, &payload)?;
        Ok(opened_to(&core_record::open(&self.keys, &rec)?))
    }

    /// The payload with its MeshCore MAC set, for a payload served with the
    /// MAC zeroed.
    #[frb(sync)]
    pub fn restore_mac(&self, payload: Vec<u8>) -> Result<Vec<u8>, MkError> {
        Ok(meshkeep_core::channel::restore_mac(&self.keys, &payload)?.to_vec())
    }
}

/// Parses the fixed header of any record.
#[frb(sync)]
pub fn parse_record_header(record: Vec<u8>) -> Result<RecordHeaderFields, MkError> {
    Ok(header_to(&RecordHeader::parse(&record)?))
}

/// A long message decoded from its coded pieces.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodedLongMessage {
    pub message: MessageId,
    pub header: RecordHeaderFields,
    pub digest: Vec<u8>,
    pub text: String,
}

/// Collects the coded pieces of long messages and decodes them with the
/// core, as raw packets do on the stock-companion path.
#[frb(opaque)]
pub struct LongMessageDecoder {
    keys: MemberKeys,
    pending: Vec<(CoreMessageId, LongAssembler)>,
}

impl LongMessageDecoder {
    #[frb(sync)]
    pub fn from_secret(secret: Vec<u8>) -> Result<LongMessageDecoder, MkError> {
        let s = ChannelSecret(fixed(&secret, "secret must be 16 bytes")?);
        Ok(LongMessageDecoder {
            keys: MemberKeys::derive(&s),
            pending: Vec::new(),
        })
    }

    /// Adds one GRP_DATA payload carrying a coded piece. Returns the decoded
    /// message when this piece completes one.
    #[frb(sync)]
    pub fn add_payload(&mut self, payload: Vec<u8>) -> Result<Option<DecodedLongMessage>, MkError> {
        let rec = meshkeep_core::channel::open(&self.keys, &payload)?;
        let (hdr, f, digest) = match core_record::open(&self.keys, &rec)? {
            meshkeep_core::record::Opened::Known {
                hdr,
                content: Content::Coded { f, digest, .. },
                ..
            } => (hdr, f, digest),
            _ => return Err(MkError::argument("payload is not a coded piece")),
        };
        let id = CoreMessageId::from_header(&hdr, digest);
        let at = match self.pending.iter().position(|(m, _)| *m == id) {
            Some(i) => i,
            None => {
                if self.pending.len() >= 2 {
                    self.pending.remove(0);
                }
                let k = usize::from(f).div_ceil(LONG_T) as u8;
                self.pending.push((id, LongAssembler::new(id, k, f)));
                self.pending.len() - 1
            }
        };
        match self.pending[at].1.add(&self.keys, &rec)? {
            Some(text) => {
                self.pending.remove(at);
                Ok(Some(DecodedLongMessage {
                    message: id_to(&id),
                    header: header_to(&hdr),
                    digest: digest.to_vec(),
                    text,
                }))
            }
            None => Ok(None),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use meshkeep_core::fec::coded::encode_long;

    #[test]
    fn long_message_decoder_collects_the_pieces() {
        let secret = [0x10u8; 16];
        let keys = MemberKeys::derive(&ChannelSecret(secret));
        let hdr = RecordHeader {
            version: 1,
            kind: 2,
            attempt: 0,
            sender_prefix: [1, 2, 3, 4],
            sender_epoch: 7,
            sequence: 1,
            timestamp: 100,
        };
        let text = "x".repeat(200);
        let pieces = encode_long(&keys, &hdr, &text).unwrap();
        let mut dec = LongMessageDecoder::from_secret(secret.to_vec()).unwrap();
        for piece in pieces {
            let payload = meshkeep_core::channel::seal(&keys, &piece)
                .unwrap()
                .to_vec();
            if let Some(got) = dec.add_payload(payload).unwrap() {
                assert_eq!(got.text, text);
                assert_eq!(got.message.sequence, 1);
                assert_eq!(got.header.timestamp, 100);
                return;
            }
        }
        panic!("message was not decoded");
    }
}

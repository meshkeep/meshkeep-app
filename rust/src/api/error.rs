//! The error every bridge call returns.

/// An error from the core or from bad arguments. In Dart it is thrown as an
/// exception.
///
/// `code` is the name of the core's `Error` variant (`Truncated`,
/// `BadLength`, `BadMac`, `BadTag`, `BadTrailer`, `WrongChannel`,
/// `UnknownVersion`, `UnknownKind`, `TooLong`, `Invalid`), or `Argument` for
/// a value of the wrong size or shape. `detail` is plain ASCII and never
/// carries keys, secrets, invite text or plaintext.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MkError {
    pub code: String,
    pub detail: String,
}

impl std::fmt::Display for MkError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        if self.detail.is_empty() {
            write!(f, "{}", self.code)
        } else {
            write!(f, "{}: {}", self.code, self.detail)
        }
    }
}

impl std::error::Error for MkError {}

impl From<meshkeep_core::Error> for MkError {
    fn from(e: meshkeep_core::Error) -> Self {
        use meshkeep_core::Error as E;
        let (code, detail) = match e {
            E::Truncated => ("Truncated", ""),
            E::BadLength => ("BadLength", ""),
            E::BadMac => ("BadMac", ""),
            E::BadTag => ("BadTag", ""),
            E::BadTrailer => ("BadTrailer", ""),
            E::WrongChannel => ("WrongChannel", ""),
            E::UnknownVersion => ("UnknownVersion", ""),
            E::UnknownKind => ("UnknownKind", ""),
            E::TooLong => ("TooLong", ""),
            E::Invalid(d) => ("Invalid", d),
            _ => ("Unknown", ""),
        };
        MkError {
            code: code.into(),
            detail: detail.into(),
        }
    }
}

impl MkError {
    pub(crate) fn argument(detail: &str) -> Self {
        MkError {
            code: "Argument".into(),
            detail: detail.into(),
        }
    }
}

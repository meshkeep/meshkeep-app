//! An in-memory journal store for the bridge's test radio.

use meshkeep_core::proto::journal::JournalStore;

#[derive(Default)]
pub(crate) struct MemJournal {
    files: [Vec<u8>; 2],
}

impl MemJournal {
    fn file(&self, file: u8) -> Result<&Vec<u8>, ()> {
        self.files.get(usize::from(file)).ok_or(())
    }

    fn file_mut(&mut self, file: u8) -> Result<&mut Vec<u8>, ()> {
        self.files.get_mut(usize::from(file)).ok_or(())
    }
}

impl JournalStore for MemJournal {
    fn len(&mut self, file: u8) -> Result<u32, ()> {
        Ok(self.file(file)?.len() as u32)
    }

    fn read(&mut self, file: u8, off: u32, buf: &mut [u8]) -> Result<(), ()> {
        let bytes = self.file(file)?;
        let start = usize::try_from(off).map_err(|_| ())?;
        let end = start.checked_add(buf.len()).ok_or(())?;
        let src = bytes.get(start..end).ok_or(())?;
        buf.copy_from_slice(src);
        Ok(())
    }

    fn append(&mut self, file: u8, bytes: &[u8]) -> Result<(), ()> {
        self.file_mut(file)?.extend_from_slice(bytes);
        Ok(())
    }

    fn reset(&mut self, file: u8) -> Result<(), ()> {
        self.file_mut(file)?.clear();
        Ok(())
    }
}

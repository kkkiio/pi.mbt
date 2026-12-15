///|
priv struct FileWriter {
  path : String
  existing : Bool
  mut file : File?
  mut closed : Bool
  ctrl : @io.BinaryWriterController
}

///|
impl @io.BinaryWriterImpl for FileWriter with fn name(_self) {
  "FileWriter"
}

///|
impl @io.BinaryWriterImpl for FileWriter with fn get_controller(self) {
  self.ctrl
}

///|
impl @io.BinaryWriterImpl for FileWriter with fn raw_write_impl(
  self,
  bytes,
  offset~,
  len~,
) {
  guard !self.closed else { fail("session journal is closed") }
  let file = match self.file {
    Some(file) => file
    None => {
      let file = open_file(self.path, self.existing)
      guard !self.closed else {
        file.close()
        fail("session journal is closed")
      }
      self.file = Some(file)
      file
    }
  }
  write_file_chunk(file, bytes, offset, len)
}

///|
impl @io.BinaryWriterImpl for FileWriter with fn flush_partial_data(self) {
  ignore(self)
}

///|
impl @io.BinaryWriter for FileWriter

///|
#warnings("-unused_value")
extend FileWriter with @io.BinaryWriter::{
  write,
  write_reader,
  flush_partial_data,
}

///|
/// A file-backed journal for one writer. Close it after pending appends finish.
pub struct FileJournal {
  priv writer : FileWriter
  priv journal : @jsonl.JsonlSessionJournal[FileWriter]
}

///|
/// Creates a journal at `path` with `cwd` in its header. The parent directory
/// must exist when the first assistant message triggers exclusive file creation.
pub fn create(path : String, cwd~ : String) -> FileJournal {
  let writer = {
    path,
    existing: false,
    file: None,
    closed: false,
    ctrl: @io.BinaryWriterController(),
  }
  { writer, journal: @jsonl.JsonlSessionJournal(writer, cwd~), }
}

///|
/// Creates a new journal at `path` and writes its header for `cwd` immediately.
/// Raises if the file already exists or the header cannot be written.
pub async fn create_persistent(path : String, cwd~ : String) -> FileJournal {
  let file = create(path, cwd~)
  errdefer file.close()
  file.journal.flush()
  file
}

///|
/// Closes a journal and releases its file handle. May be called more than once.
pub fn FileJournal::close(self : FileJournal) -> Unit {
  self.writer.closed = true
  if self.writer.file is Some(file) {
    file.close()
    self.writer.file = None
  }
}

///|
pub extend FileJournal with @agent_session.SessionJournal::{
  append,
  generate_id,
  get_entries,
}

///|
pub impl @agent_session.SessionJournal for FileJournal with fn append(
  self,
  entries,
) {
  guard !self.writer.closed else { fail("session journal is closed") }
  self.journal.append(entries)
}

///|
pub impl @agent_session.SessionJournal for FileJournal with fn generate_id(self) {
  self.journal.generate_id()
}

///|
pub impl @agent_session.SessionJournal for FileJournal with fn get_entries(self) {
  self.journal.get_entries()
}

///|
fn complete_prefix(bytes : Bytes) -> BytesView {
  for i = bytes.length() - 1; i >= 0; i = i - 1 {
    if bytes[i] == b'\n' {
      return bytes[:i + 1]
    }
  }
  bytes[:0]
}

///|
async fn read_journal_bytes(path : String) -> Bytes {
  read_bytes(path) catch {
    err => fail("failed to read session journal at \{path}: \{err}")
  }
}

///|
fn decode_file(
  bytes : Bytes,
  path : String,
) -> (Array[@agent_session.SessionEntry], Bytes?) raise Failure {
  let complete = complete_prefix(bytes)
  let (content, repair) = if complete.length() == bytes.length() {
    (complete, None)
  } else {
    let tail = bytes[complete.length():]
    let valid = try {
      ignore(@json.parse(@utf8.decode(tail)))
      true
    } catch {
      _ => false
    }
    if valid {
      (bytes[:], Some(bytes + b"\n"))
    } else {
      guard !complete.is_empty() else {
        fail("session journal at \{path} has no complete header")
      }
      (complete, Some(complete.to_owned()))
    }
  }
  let entries = @jsonl.decode(@utf8.decode(content)[:]) catch {
    err => fail("session journal at \{path}: \{err}")
  }
  (entries, repair)
}

///|
/// Reads entries in file order, ignoring a torn final line without modifying `path`.
pub async fn read(path : String) -> Array[@agent_session.SessionEntry] {
  let (entries, _) = decode_file(read_journal_bytes(path), path)
  entries
}

///|
/// Opens the active branch in `path` for appending with a single writer.
/// Validates the journal before repairing a torn or unterminated final line.
/// If the file is empty, `cwd` supplies the new header's working directory.
pub async fn open(path : String, cwd~ : String = "") -> FileJournal {
  let bytes = read_journal_bytes(path)
  let (entries, repair) = decode_file(bytes, path)
  let writer = {
    path,
    existing: true,
    file: None,
    closed: false,
    ctrl: @io.BinaryWriterController(),
  }
  let journal = if bytes.is_empty() {
    @jsonl.JsonlSessionJournal(writer, cwd~)
  } else {
    @jsonl.JsonlSessionJournal::from_entries(writer, entries[:])
  }
  if repair is Some(bytes) {
    replace_file(path, bytes) catch {
      err => fail("failed to repair session journal at \{path}: \{err}")
    }
  }
  { writer, journal, }
}

///|
/// Lists session names without the `.jsonl` suffix in descending name order.
/// A missing directory yields an empty list.
#warnings("-unused_async")
pub async fn list(dir : String) -> Array[String] {
  guard @xfs.path_exists(dir) else { return [] }
  let names = []
  for name in @xfs.read_dir(dir) {
    if name.has_suffix(".jsonl") {
      names.push(name[:name.length() - 6].to_owned())
    }
  }
  names.sort()
  names.rev()
}

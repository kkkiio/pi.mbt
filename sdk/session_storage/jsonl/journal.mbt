///|
/// Pi v3 JSONL journal backed by a caller-owned writer.
pub struct JsonlSessionJournal[W] {
  priv writer : W
  priv entries : Array[@agent_session.SessionEntry]
  priv ids : Set[String]
  priv rand : @random.Rand
  priv cwd : String
  priv header_id : String
  priv created_at : UInt64
  priv start_index : Int32
  priv mut flushed : Bool
  priv mut appending : Bool
  priv mut failed : Bool
  priv now : () -> UInt64
}

///|
/// Creates a JSONL journal with optional preloaded context. A fresh journal
/// writes its header and new entries when the first assistant message is appended.
pub fn[W] JsonlSessionJournal::JsonlSessionJournal(
  writer : W,
  entries~ : ArrayView[@agent_session.SessionEntry] = [],
  rand~ : @random.Rand = @random.Rand(),
  cwd~ : String = "",
  now~ : () -> UInt64 = @env.now,
  fresh~ : Bool = true,
) -> JsonlSessionJournal[W] {
  let ids = Set([])
  for entry in entries {
    ids.insert(entry.id)
  }
  {
    writer,
    entries: entries.to_owned(),
    ids,
    header_id: make_id(rand, ids),
    created_at: now(),
    rand,
    cwd,
    start_index: entries.length(),
    flushed: !fresh,
    appending: false,
    failed: false,
    now,
  }
}

///|
/// Opens a writer for an existing journal. The last entry selects the active
/// branch, and IDs from the complete history remain reserved.
pub fn[W] JsonlSessionJournal::from_entries(
  writer : W,
  entries : ArrayView[@agent_session.SessionEntry],
  now~ : () -> UInt64 = @env.now,
) -> JsonlSessionJournal[W] raise Failure {
  let active = active_entries(entries)
  let journal = JsonlSessionJournal(
    writer,
    entries=active[:],
    now~,
    fresh=false,
  )
  for entry in entries {
    journal.ids.insert(entry.id)
  }
  journal
}

///|
fn make_id(rand : @random.Rand, ids : Set[String]) -> String {
  for ;; {
    let digits = rand.uint64().to_string()
    let id = digits[:digits.length().min(8)].to_owned()
    if !ids.contains(id) {
      return id
    }
  }
}

///|
pub extend JsonlSessionJournal with @agent_session.SessionJournal::{
  get_entries,
  append,
  generate_id,
}

///|
/// Appends one batch. Entries become visible after any required writer call
/// succeeds. A failed writer may have written a prefix, so reopen before retrying.
pub impl[W : @io.BinaryWriter] @agent_session.SessionJournal for JsonlSessionJournal[
  W,
] with fn append(self, provisioned) {
  guard !self.appending && !self.failed else {
    fail("JSONL journal is busy or requires reopening after a write failure")
  }
  self.appending = true
  defer {
    self.appending = false
  }
  let stored : Array[@agent_session.SessionEntry] = []
  let new_ids = Set([])
  let mut leaf_id = self.entries.last().map(entry => entry.id)
  let mut has_assistant = false
  for p in provisioned {
    guard !self.ids.contains(p.id) && !new_ids.contains(p.id) else {
      fail("duplicate session entry ID: \{p.id}")
    }
    stored.push({
      id: p.id,
      parent_id: leaf_id,
      timestamp: (self.now)(),
      content: p.content,
    })
    new_ids.insert(p.id)
    leaf_id = Some(p.id)
    has_assistant = has_assistant || p.content is Message(Assistant(_))
  }
  if !stored.is_empty() && (self.flushed || has_assistant) {
    self.write_entries(stored)
  }
  self.entries.append(stored)
  for id in new_ids {
    self.ids.insert(id)
  }
  stored
}

///|
pub impl[W : @io.BinaryWriter] @agent_session.SessionJournal for JsonlSessionJournal[
  W,
] with fn get_entries(self) {
  self.entries
}

///|
pub impl[W : @io.BinaryWriter] @agent_session.SessionJournal for JsonlSessionJournal[
  W,
] with fn generate_id(self) {
  make_id(self.rand, self.ids)
}

///|
/// Persists the header and any buffered entries, even before the first reply.
/// Raises if a write is in progress or fails.
pub async fn[W : @io.BinaryWriter] JsonlSessionJournal::flush(
  self : JsonlSessionJournal[W],
) -> Unit {
  guard !self.appending && !self.failed else {
    fail("JSONL journal is busy or requires reopening after a write failure")
  }
  if !self.flushed {
    self.appending = true
    defer {
      self.appending = false
    }
    self.write_entries([])
  }
}

///|
async fn[W : @io.BinaryWriter] JsonlSessionJournal::write_entries(
  self : JsonlSessionJournal[W],
  stored : ArrayView[@agent_session.SessionEntry],
) -> Unit {
  let output = StringBuilder()
  if !self.flushed {
    let header : Json = {
      "type": "session",
      "version": 3,
      "id": self.header_id,
      "timestamp": @agent_session.format_journal_timestamp(self.created_at),
      "cwd": self.cwd,
    }
    output.write_string(header.stringify())
    output.write_char('\n')
    for entry in self.entries[self.start_index:] {
      output.write_string(entry.to_json().stringify())
      output.write_char('\n')
    }
  }
  for entry in stored {
    output.write_string(entry.to_json().stringify())
    output.write_char('\n')
  }
  self.failed = true
  self.writer.write(@utf8.encode(output.to_string()))
  self.failed = false
  self.flushed = true
}

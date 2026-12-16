///|
priv struct ListedSession {
  session_id : String
  cwd : String
  title : String?
  updated_at : String
  updated_ms : UInt64
}

///|
let session_list_page_size : Int32 = 50

///|
fn read_session_head(path : String) -> String {
  let bytes = @coding_agent.read_file_at(path, position=0, length=64 * 1024) catch {
    _ => b""
  }
  @utf8.decode_lossy(bytes)
}

///|
fn parse_session_cwd(line : StringView) -> String? {
  let json = @json.parse(line) catch { _ => return None }
  guard json is Object(fields) else { return None }
  guard fields.get("type") is Some(String("session")) else { return None }
  guard fields.get("version") is Some(Number(version, ..)) && version == 3 else {
    return None
  }
  guard fields.get("cwd") is Some(String(cwd)) && cwd.has_prefix("/") else {
    return None
  }
  Some(cwd)
}

///|
fn title_from_text(text : String) -> String? {
  let out = StringBuilder()
  let mut has_text = false
  let mut pending_space = false
  let mut count = 0
  for ch in text {
    if ch.is_whitespace() {
      if has_text {
        pending_space = true
      }
    } else {
      if count >= 80 {
        break
      }
      if pending_space {
        out.write_char(' ')
        count += 1
        if count >= 80 {
          break
        }
      }
      out.write_char(ch)
      count += 1
      has_text = true
      pending_space = false
    }
  }
  if count == 0 {
    None
  } else {
    Some(out.to_string())
  }
}

///|
fn user_title_from_line(line : StringView) -> String? {
  let json = @json.parse(line) catch { _ => return None }
  guard json is Object(fields) else { return None }
  guard fields.get("type") is Some(String("message")) else { return None }
  guard fields.get("message") is Some(Object(message)) else { return None }
  guard message.get("role") is Some(String("user")) else { return None }
  match message.get("content") {
    Some(String(text)) => title_from_text(text)
    Some(Array(blocks)) => {
      let texts : Array[String] = []
      for block in blocks {
        match block {
          { "type": "text", "text": String(text), .. } => texts.push(text)
          _ => ()
        }
      }
      if texts.is_empty() {
        None
      } else {
        title_from_text(texts.join(" "))
      }
    }
    _ => None
  }
}

///|
fn session_mtime_ms(path : String) -> UInt64? {
  let timestamp = @xfs.mtime(path) catch { _ => return None }
  let millis = timestamp.sec() * 1000 +
    (timestamp.nsec() / 1_000_000).to_int64()
  if millis < 0 {
    None
  } else {
    Some(millis.reinterpret_as_uint64())
  }
}

///|
fn listed_session(
  path : String,
  session_id : String,
  cwd_filter : String?,
) -> ListedSession? {
  let head = read_session_head(path)
  let mut session_cwd : String? = None
  let mut title : String? = None
  let mut first_line = true
  for line in head.split("\n") {
    let line = line.trim()
    if line.is_empty() {
      continue
    }
    if first_line {
      first_line = false
      match parse_session_cwd(line) {
        Some(cwd) => session_cwd = Some(cwd)
        None => return None
      }
    } else if title is None {
      title = user_title_from_line(line)
    } else {
      break
    }
  }
  guard session_cwd is Some(cwd) else { return None }
  match cwd_filter {
    Some(wanted) if wanted != cwd => return None
    _ => ()
  }
  guard session_mtime_ms(path) is Some(updated_ms) else { return None }
  Some({
    session_id,
    cwd,
    title,
    updated_at: @agent_session.format_journal_timestamp(updated_ms),
    updated_ms,
  })
}

///|
fn collect_sessions(
  dir : String,
  cwd_filter : String?,
  seen_ids : Set[String],
  out : Array[ListedSession],
) -> Unit {
  let names = @coding_agent.read_dir(dir) catch { _ => return }
  for name in names {
    guard name.has_suffix(".jsonl") else { continue }
    let session_id = name[:name.length() - 6].to_owned()
    if seen_ids.contains(session_id) {
      continue
    }
    let path = if dir.has_suffix("/") {
      "\{dir}\{name}"
    } else {
      "\{dir}/\{name}"
    }
    match listed_session(path, session_id, cwd_filter) {
      Some(session) => {
        seen_ids.insert(session_id)
        out.push(session)
      }
      None => ()
    }
  }
}

///|
fn list_persisted_sessions(
  dirs : Array[String],
  cwd_filter : String?,
) -> Array[ListedSession] {
  let seen_dirs = Set([])
  let seen_ids = Set([])
  let out : Array[ListedSession] = []
  for dir in dirs {
    if seen_dirs.contains(dir) {
      continue
    }
    seen_dirs.insert(dir)
    collect_sessions(dir, cwd_filter, seen_ids, out)
  }
  out.sort_by((a, b) => {
    if a.updated_ms > b.updated_ms {
      -1
    } else if a.updated_ms < b.updated_ms {
      1
    } else {
      b.session_id.compare(a.session_id)
    }
  })
  out
}

///|
fn parse_cursor_offset(cursor : String) -> Int32 {
  if cursor.is_empty() {
    return 0
  }
  let mut value = 0
  for ch in cursor {
    if !ch.is_ascii_digit() {
      return 0
    }
    if value > 1_000_000 {
      return 0
    }
    value = value * 10 + (ch.to_int() - 48)
  }
  value
}

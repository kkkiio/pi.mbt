///|
/// Decodes a Pi v3 journal into entries in file order. Empty input yields no
/// entries. Raises Failure for an invalid header or malformed entry.
pub fn decode(
  content : StringView,
) -> Array[@agent_session.SessionEntry] raise Failure {
  let entries = []
  let mut has_header = false
  for i, line in content.split("\n") {
    guard !line.is_empty() else { continue }
    let json = @json.parse(line) catch {
      _ => fail("session journal has invalid JSON at line \{i + 1}")
    }
    if !has_header {
      guard json
        is {
          "type": "session",
          "version": Number(version, ..),
          "id": String(_),
          "timestamp": String(_),
          "cwd": String(_),
          ..
        } &&
        version == 3 else {
        fail("session journal has an invalid or unsupported header")
      }
      has_header = true
    } else {
      let entry = @json.from_json(json) catch {
        err =>
          fail("session journal has invalid entry at line \{i + 1}: \{err}")
      }
      entries.push(entry)
    }
  }
  guard has_header || content.is_empty() else {
    fail("session journal has no header")
  }
  entries
}

///|
/// Returns the parent chain ending at the last entry in file order.
/// A missing parent ends the chain. A parent cycle raises Failure.
pub fn active_entries(
  entries : ArrayView[@agent_session.SessionEntry],
) -> Array[@agent_session.SessionEntry] raise Failure {
  let by_id : Map[String, @agent_session.SessionEntry] = Map([])
  for entry in entries {
    by_id[entry.id] = entry
  }
  let path = []
  let mut current = entries.last()
  while current is Some(entry) {
    guard path.length() < entries.length() else {
      fail("session journal has a parentId cycle")
    }
    path.push(entry)
    current = entry.parent_id.bind(id => by_id.get(id))
  }
  path.rev()
}

///|
/// Result of picking a session by prefix.
#derive(Eq, Debug)
pub(all) enum SessionPick {
  /// Unique matching session name.
  Found(String)
  /// No sessions exist or no session matches the prefix.
  None
  /// Multiple sessions match the prefix.
  Ambiguous(Array[String])
}

///|
pub extend SessionPick with Eq::{not_equal, equal}

///|
pub extend SessionPick with @debug.Debug::{to_repr}

///|
/// Selects a session from `sessions` by `prefix` (an empty prefix selects `sessions[0]`).
pub fn pick_session(
  sessions : ArrayView[String],
  prefix : String,
) -> SessionPick {
  if prefix.is_empty() {
    if sessions.length() == 0 {
      SessionPick::None
    } else {
      SessionPick::Found(sessions[0])
    }
  } else {
    let matches : Array[String] = []
    for name in sessions {
      if name.has_prefix(prefix) {
        matches.push(name)
      }
    }
    if matches.length() == 0 {
      SessionPick::None
    } else if matches.length() == 1 {
      SessionPick::Found(matches[0])
    } else {
      SessionPick::Ambiguous(matches)
    }
  }
}

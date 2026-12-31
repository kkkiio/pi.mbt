///|
/// A validated replacement against LF-normalized content: `new_text` replaces
/// the `match_length` code units at `match_index`.
priv struct TextReplacement {
  match_index : Int32
  match_length : Int32
  new_text : String
}

///|
/// A model-facing edit failure: old text missing, not unique, overlapping, or
/// producing no change. `EditError(message)` carries the message as shown.
pub(all) suberror EditError {
  EditError(String)
}

///|
pub impl Show for EditError with fn output(self, logger) {
  let EditError(message) = self
  logger.write_string(message)
}

///|
pub extend EditError with Show::{to_string, output}

///|
/// Replace CRLF and lone CR line endings with LF.
fn normalize_to_lf(text : String) -> String {
  if !text.contains("\r") {
    return text
  }
  let out = StringBuilder()
  let n = text.length()
  let mut start = 0
  let mut i = 0
  while i < n {
    if text[i] == '\r' {
      out.write_stringview(text[start:i])
      out.write_string("\n")
      i = if i + 1 < n && text[i + 1] == '\n' { i + 2 } else { i + 1 }
      start = i
    } else {
      i = i + 1
    }
  }
  out.write_stringview(text[start:])
  out.to_string()
}

///|
/// Number of occurrences of `needle` in `text`, including overlapping ones,
/// so an ambiguous match such as `ana` in `banana` counts twice.
fn count_occurrences(text : String, needle : String) -> Int32 {
  if needle.is_empty() {
    return 0
  }
  let mut count = 0
  let mut from = 0
  while from <= text.length() {
    match text[from:].find(needle) {
      None => break
      Some(i) => {
        count = count + 1
        from = from + i + 1
      }
    }
  }
  count
}

///|
fn empty_old_text_error(
  path : String,
  index : Int32,
  total : Int32,
) -> EditError {
  if total == 1 {
    return EditError("oldText must not be empty in \{path}.")
  }
  EditError("edits[\{index}].oldText must not be empty in \{path}.")
}

///|
fn not_found_error(path : String, index : Int32, total : Int32) -> EditError {
  if total == 1 {
    return EditError(
      "Could not find the exact text in \{path}. The old text must match exactly including all whitespace and newlines.",
    )
  }
  EditError(
    "Could not find edits[\{index}] in \{path}. The oldText must match exactly including all whitespace and newlines.",
  )
}

///|
fn duplicate_error(
  path : String,
  index : Int32,
  total : Int32,
  occurrences : Int32,
) -> EditError {
  if total == 1 {
    return EditError(
      "Found \{occurrences} occurrences of the text in \{path}. The text must be unique. Please provide more context to make it unique.",
    )
  }
  EditError(
    "Found \{occurrences} occurrences of edits[\{index}] in \{path}. Each oldText must be unique. Please provide more context to make it unique.",
  )
}

///|
fn no_change_error(path : String, total : Int32) -> EditError {
  if total == 1 {
    return EditError(
      "No changes made to \{path}. The replacement produced identical content. This might indicate an issue with special characters or the text not existing as expected.",
    )
  }
  EditError(
    "No changes made to \{path}. The replacements produced identical content.",
  )
}

///|
/// Validate `edits` against LF-normalized `content` and return the sorted,
/// non-overlapping replacements that turn `content` into the edited result.
///
/// Every `old_text` must match exactly once; all edits match the same original
/// content, not each other's results. Raises `EditError` with a model-facing
/// message otherwise.
fn plan_edits(
  content : String,
  edits : Array[(String, String)],
  path : String,
) -> Array[TextReplacement] raise EditError {
  let total = edits.length()
  for i, edit in edits {
    if edit.0.is_empty() {
      raise empty_old_text_error(path, i, total)
    }
  }
  let matched : Array[(Int32, TextReplacement)] = []
  for i, edit in edits {
    let (old_text, new_text) = edit
    let index = content.find(old_text)
    if index is None {
      raise not_found_error(path, i, total)
    }
    let occurrences = count_occurrences(content, old_text)
    if occurrences > 1 {
      raise duplicate_error(path, i, total, occurrences)
    }
    matched.push(
      (
        i,
        {
          match_index: index.unwrap(),
          match_length: old_text.length(),
          new_text,
        },
      ),
    )
  }
  matched.sort_by((a, b) => a.1.match_index - b.1.match_index)
  for i, pair in matched {
    if i > 0 {
      let previous = matched[i - 1].1
      let current = pair.1
      if previous.match_index + previous.match_length > current.match_index {
        raise EditError(
          "edits[\{matched[i - 1].0}] and edits[\{pair.0}] overlap in \{path}. Merge them into one edit or target disjoint regions.",
        )
      }
    }
  }
  if apply_replacements(content, matched.map(pair => pair.1), 0) == content {
    raise no_change_error(path, total)
  }
  matched.map(pair => pair.1)
}

///|
/// Apply sorted, non-overlapping `replacements` to `content`, skipping the
/// first `offset` code units when locating each match.
fn apply_replacements(
  content : String,
  replacements : Array[TextReplacement],
  offset : Int32,
) -> String {
  let out = StringBuilder()
  let mut position = 0
  for replacement in replacements {
    let at = replacement.match_index - offset
    out.write_stringview(content[position:at])
    out.write_string(replacement.new_text)
    position = at + replacement.match_length
  }
  out.write_stringview(content[position:])
  out.to_string()
}

///|
/// Splice replacements matched against LF-normalized content back into
/// `original`, so untouched text keeps its bytes, including CRLF line endings.
/// Line breaks in each replacement adopt the line ending of the line where its
/// range starts.
fn apply_replacements_to_original(
  original : String,
  replacements : Array[TextReplacement],
) -> String {
  let crlf_positions : Array[Int32] = []
  let mut cursor = 0
  while cursor < original.length() {
    match original[cursor:].find("\r\n") {
      None => break
      Some(i) => {
        crlf_positions.push(cursor + i)
        cursor = cursor + i + 2
      }
    }
  }
  let crlf_before = fn(offset : Int32) -> Int32 {
    crlf_count_before(crlf_positions, offset)
  }
  let to_original = fn(offset : Int32) -> Int32 { offset + crlf_before(offset) }
  let parts : Array[String] = []
  let ends_with_cr : Ref[Bool] = Ref(false)
  let mut position = 0
  for replacement in replacements {
    let start = to_original(replacement.match_index)
    let ending = line_ending_at(original, start)
    push_part(parts, ends_with_cr, original[position:start].to_owned())
    push_part(
      parts,
      ends_with_cr,
      if ending == "\n" {
        replacement.new_text
      } else {
        replace_all(replacement.new_text, "\n", ending)
      },
    )
    position = to_original(replacement.match_index + replacement.match_length)
  }
  push_part(parts, ends_with_cr, original[position:].to_owned())
  parts.join("")
}

///|
/// Number of CRLF positions whose normalized offset falls below `offset`.
/// The LF of the n-th CRLF sits at p - n in the normalized text, so counting
/// them maps a normalized offset back to the original, and a replacement
/// range covering that LF covers the whole CRLF.
fn crlf_count_before(crlf_positions : Array[Int32], offset : Int32) -> Int32 {
  let mut lo = 0
  let mut hi = crlf_positions.length()
  while lo < hi {
    let mid = (lo + hi) / 2
    if crlf_positions[mid] - mid < offset {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  lo
}

///|
/// The line ending of the line containing `offset`: its own LF or CRLF, or
/// that of the line before for an unterminated last line. A lone CR only
/// counts in files without any LF; elsewhere it is more likely a control
/// character inside a line.
fn line_ending_at(content : String, offset : Int32) -> String {
  let at = match content[offset:].find("\n") {
    Some(i) => Some(offset + i)
    None => content[:offset + 1].rev_find("\n")
  }
  match at {
    None => if content.contains("\r") { "\r" } else { "\n" }
    Some(at) => if at > 0 && content[at - 1] == '\r' { "\r\n" } else { "\n" }
  }
}

///|
/// Append `part` to `parts`, inserting an LF when a kept CR at a seam would
/// otherwise merge with an LF opening the next part, so the written file has
/// the line breaks the diff shows. Tracks a trailing CR in `ends_with_cr`.
fn push_part(
  parts : Array[String],
  ends_with_cr : Ref[Bool],
  part : String,
) -> Unit {
  if part.is_empty() {
    return
  }
  if ends_with_cr.val && part[0] == '\n' {
    parts.push("\n")
  }
  parts.push(part)
  ends_with_cr.val = part[part.length() - 1] == '\r'
}

///|
/// Replace every occurrence of `from` with `to`.
fn replace_all(text : String, from : String, to : String) -> String {
  if !text.contains(from) {
    return text
  }
  let out = StringBuilder()
  let mut start = 0
  let mut i = 0
  while i < text.length() {
    match text[i:].find(from) {
      None => break
      Some(at) => {
        out.write_stringview(text[start:i + at])
        out.write_string(to)
        i = i + at + from.length()
        start = i
      }
    }
  }
  out.write_stringview(text[start:])
  out.to_string()
}

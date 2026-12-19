///|
const HEAD_UNITS = 4000

///|
const TAIL_UNITS = 8000

///|
const HEAD_BYTES : Int32 = HEAD_UNITS * 3 + 8

///|
const TAIL_BYTES : Int32 = TAIL_UNITS * 3 + 8

///|
priv struct PreviewWindow {
  mut head : Bytes
  mut tail : Bytes
}

///|
fn PreviewWindow::push(self : PreviewWindow, chunk : Bytes) -> Unit {
  let n = @cmp.minimum(HEAD_BYTES - self.head.length(), chunk.length())
  if n > 0 {
    self.head = self.head + chunk[:n].to_owned()
  }
  if chunk.length() - n >= TAIL_BYTES {
    self.tail = chunk[chunk.length() - TAIL_BYTES:].to_owned()
  } else if chunk.length() > n {
    self.tail = self.tail + chunk[n:].to_owned()
    if self.tail.length() > TAIL_BYTES * 2 {
      self.tail = self.tail[self.tail.length() - TAIL_BYTES:].to_owned()
    }
  }
}

///|
fn read_window(path : String, size : Int64) -> PreviewWindow raise FsError {
  let head_len = @cmp.minimum(size, HEAD_BYTES.to_int64()).to_int()
  let tail_len = @cmp.minimum(size - head_len.to_int64(), TAIL_BYTES.to_int64()).to_int()
  let head = read_file_at(path, position=0, length=head_len)
  let tail = read_file_at(
    path,
    position=size - tail_len.to_int64(),
    length=tail_len,
  )
  guard head.length() == head_len && tail.length() == tail_len else {
    raise FsError("short read from \{path}")
  }
  { head, tail, }
}

///|
fn byte_offset(raw : BytesView, prefix : StringView) -> Int32 {
  if !prefix.contains("�") {
    return @utf8.encode(prefix).length()
  }
  let mut low = 0
  let mut high = raw.length()
  while low < high {
    let mid = (low + high + 1) / 2
    if @utf8.decode_lossy(raw[:mid]).length() <= prefix.length() {
      low = mid
    } else {
      high = mid - 1
    }
  }
  low
}

///|
fn preview_head(text : String) -> StringView {
  let end = if text[HEAD_UNITS] >= 0xdc00 && text[HEAD_UNITS] <= 0xdfff {
    HEAD_UNITS - 1
  } else {
    HEAD_UNITS
  }
  match text[:end].rev_find("\n") {
    Some(i) if i + 1 >= HEAD_UNITS / 2 => text[:i + 1]
    _ => text[:end]
  }
}

///|
fn preview_tail(text : String) -> StringView {
  let cut = text.length() - TAIL_UNITS
  let start = if text[cut] >= 0xdc00 && text[cut] <= 0xdfff {
    cut + 1
  } else {
    cut
  }
  if text[start - 1] == '\n' {
    return text[start:]
  }
  match text[start:].find("\n") {
    Some(i) if text.length() - start - i - 1 >= TAIL_UNITS / 2 =>
      text[start + i + 1:]
    _ => text[start:]
  }
}

///|
priv enum PreviewParts {
  Complete(String)
  Split(String, String, Int64)
}

///|
fn PreviewWindow::parts(
  self : PreviewWindow,
  size : Int64,
  running : Bool,
) -> PreviewParts {
  let whole = size <= (HEAD_BYTES + TAIL_BYTES).to_int64()
  let first = if whole { self.head + self.tail } else { self.head }
  let last = if whole { first } else { self.tail }
  let end = if running { complete_utf8_end(last) } else { last.length() }
  let front = first[:if whole { end } else { first.length() }]
  let text = @utf8.decode_lossy(front)
  if whole && text.length() <= HEAD_UNITS + TAIL_UNITS {
    return Complete(text)
  }
  let back = if whole { front } else { last[:end] }
  let suffix = if whole { text } else { @utf8.decode_lossy(back) }
  let head = preview_head(text)
  let tail = preview_tail(suffix)
  let head_end = byte_offset(front, head)
  let tail_start = if tail.contains("�") {
    byte_offset(back, suffix[:suffix.length() - tail.length()])
  } else {
    back.length() - @utf8.encode(tail).length()
  }
  let base = if whole { 0L } else { size - last.length().to_int64() }
  Split(
    head.to_owned(),
    tail.to_owned(),
    base + tail_start.to_int64() - head_end.to_int64(),
  )
}

///|
/// Command text and the raw byte count omitted from its linked log, if truncated.
pub struct CommandPreview {
  content : String
  full_output_path : String?
  omitted_bytes : Int64
}

///|
/// Format a Bash search example with the log path quoted as one argument.
pub fn log_search_hint(path : String) -> String {
  let quoted = path.replace_all(old="'", new="'\\''")
  "[Search: grep -n -- 'pattern' '\{quoted}']"
}

///|
fn PreviewParts::render(self : PreviewParts, path : String?) -> CommandPreview {
  match self {
    Complete(content) => { content, full_output_path: None, omitted_bytes: 0, }
    Split(head, tail, omitted) => {
      let path = path.unwrap()
      let marker = "[... \{omitted} bytes omitted ...]\n[Full output: \{path}]\n\{log_search_hint(path)}"
      {
        content: "\{head}\n\{marker}\n\{tail}",
        full_output_path: Some(path),
        omitted_bytes: omitted,
      }
    }
  }
}

///|
/// Preview a log at its current size. Running logs defer incomplete UTF-8.
/// Raises FsError when the snapshot cannot be read.
pub fn read_command_preview(
  path : String,
  running~ : Bool,
) -> CommandPreview raise FsError {
  let size = file_size(path)
  read_window(path, size).parts(size, running).render(Some(path))
}

///|
/// Preview the accumulated stream, saving truncated output to a searchable file.
/// Raises FsError if the log cannot be saved or read.
pub fn OutputAccumulator::command_preview(
  self : OutputAccumulator,
) -> CommandPreview raise FsError {
  let size = self.total_raw_bytes.to_int64()
  let window = match self.preview_window {
    Some(window) => window
    None => {
      let window = match self.temp_file_path {
        Some(path) => read_window(path, size)
        None => {
          let window : PreviewWindow = { head: b"", tail: b"", }
          for chunk in self.raw_chunks {
            window.push(chunk)
          }
          window
        }
      }
      self.preview_window = Some(window)
      window
    }
  }
  let parts = window.parts(size, !self.finished)
  if parts is Split(_, _, _) {
    self.ensure_temp_file()
  }
  parts.render(self.temp_file_path)
}

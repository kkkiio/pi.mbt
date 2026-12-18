///|
#derive(Eq, @debug.Debug)
pub(all) struct TruncationResult {
  content : String
  truncated : Bool
  truncated_by : String?
  total_lines : Int32
  total_bytes : Int32
  output_lines : Int32
  output_bytes : Int32
  last_line_partial : Bool
  first_line_exceeds_limit : Bool
  max_lines : Int32
  max_bytes : Int32
}

///|
pub extend TruncationResult with Eq::{not_equal, equal}

///|
pub extend TruncationResult with @debug.Debug::{to_repr}

///|
pub impl ToJson for TruncationResult with fn to_json(self : TruncationResult) -> Json {
  {
    "content": self.content,
    "truncated": self.truncated,
    "truncatedBy": match self.truncated_by {
      Some(value) => Json(value)
      None => null
    },
    "totalLines": self.total_lines,
    "totalBytes": self.total_bytes,
    "outputLines": self.output_lines,
    "outputBytes": self.output_bytes,
    "lastLinePartial": self.last_line_partial,
    "firstLineExceedsLimit": self.first_line_exceeds_limit,
    "maxLines": self.max_lines,
    "maxBytes": self.max_bytes,
  }
}

///|
pub extend TruncationResult with ToJson::{to_json}

///|
#derive(Eq, @debug.Debug)
pub(all) struct OutputSnapshot {
  content : String
  truncation : TruncationResult
  full_output_path : String?
}

///|
pub extend OutputSnapshot with Eq::{not_equal, equal}

///|
pub extend OutputSnapshot with @debug.Debug::{to_repr}

///|
pub impl ToJson for OutputSnapshot with fn to_json(self : OutputSnapshot) -> Json {
  {
    "content": self.content,
    "truncation": self.truncation,
    "fullOutputPath": match self.full_output_path {
      Some(value) => Json(value)
      None => null
    },
  }
}

///|
pub extend OutputSnapshot with ToJson::{to_json}

///|
/// Incrementally tracks streaming output with bounded memory.
///
/// Input is decoded as a continuous UTF-8 stream. Display snapshots retain
/// only a rolling tail, while output that exceeds either limit is preserved in
/// a temporary file as its original bytes.
pub struct OutputAccumulator {
  max_lines : Int32
  max_bytes : Int32
  max_rolling_bytes : Int32
  temp_file_prefix : String
  spill_path : String?
  raw_chunks : Array[Bytes]
  mut tail : Bytes
  mut tail_starts_at_line_boundary : Bool
  mut pending_utf8 : Bytes
  mut decoder_started : Bool
  mut total_raw_bytes : Int32
  mut total_decoded_bytes : Int32
  mut completed_lines : Int32
  mut total_lines : Int32
  mut current_line_bytes : Int32
  mut has_open_line : Bool
  mut finished : Bool
  mut temp_file_path : String?
  mut temp_file : FsFile?
}

///|
fn create_temp_output_file(prefix : String) -> (String, FsFile) raise FsError {
  let directory = create_temp_dir(prefix)
  let path = "\{directory}/output.log"
  let file = create_file(path)
  (path, file)
}

///|
pub fn OutputAccumulator::OutputAccumulator(
  max_lines~ : Int32,
  max_bytes~ : Int32,
  max_rolling_bytes~ : Int32 = @cmp.maximum(max_bytes * 2, 1),
  temp_file_prefix~ : String = "pim-output",
  spill_path~ : String? = None,
) -> OutputAccumulator {
  {
    max_lines,
    max_bytes,
    max_rolling_bytes,
    temp_file_prefix,
    spill_path,
    raw_chunks: [],
    tail: b"",
    tail_starts_at_line_boundary: true,
    pending_utf8: b"",
    decoder_started: false,
    total_raw_bytes: 0,
    total_decoded_bytes: 0,
    completed_lines: 0,
    total_lines: 0,
    current_line_bytes: 0,
    has_open_line: false,
    finished: false,
    temp_file_path: None,
    temp_file: None,
  }
}

///|
pub fn OutputAccumulator::append(
  self : OutputAccumulator,
  data : BytesView,
) -> Unit raise {
  if self.finished {
    fail("Cannot append to a finished output accumulator")
  }
  let chunk = data.to_owned()
  self.total_raw_bytes += chunk.length()
  let input = self.pending_utf8 + chunk
  let mut decode_end = input.length()
  if !input.is_empty() {
    let mut index = input.length() - 1
    let mut continuation_bytes = 0
    while index >= 0 && continuation_bytes < 3 {
      let byte = input[index].to_int()
      if (byte & 0xc0) != 0x80 {
        break
      }
      continuation_bytes += 1
      index -= 1
    }
    if index >= 0 {
      let leading = input[index].to_int()
      let expected = if leading >= 0xc2 && leading <= 0xdf {
        2
      } else if leading >= 0xe0 && leading <= 0xef {
        3
      } else if leading >= 0xf0 && leading <= 0xf4 {
        4
      } else {
        0
      }
      if expected > input.length() - index {
        decode_end = index
      }
    }
  }
  self.pending_utf8 = input[decode_end:].to_owned()
  if decode_end > 0 {
    let decoded = @utf8.decode_lossy(
      input[:decode_end],
      ignore_bom=self.decoder_started,
    )
    self.decoder_started = true
    let decoded_bytes = @utf8.encode(decoded)
    self.total_decoded_bytes += decoded_bytes.length()
    self.tail = self.tail + decoded_bytes
    let mut newline_count = 0
    let mut last_newline = -1
    for i, byte in decoded_bytes {
      if byte == b'\n' {
        newline_count += 1
        last_newline = i
      }
    }
    if newline_count == 0 {
      self.current_line_bytes += decoded_bytes.length()
      self.has_open_line = true
    } else {
      self.completed_lines += newline_count
      self.current_line_bytes = decoded_bytes.length() - last_newline - 1
      self.has_open_line = self.current_line_bytes > 0
    }
    self.total_lines = self.completed_lines +
      (if self.has_open_line { 1 } else { 0 })
    if self.tail.length() > self.max_rolling_bytes * 2 {
      let mut start = self.tail.length() - self.max_rolling_bytes
      while start < self.tail.length() &&
            (self.tail[start].to_int() & 0xc0) == 0x80 {
        start += 1
      }
      self.tail_starts_at_line_boundary = if start == 0 {
        self.tail_starts_at_line_boundary
      } else {
        self.tail[start - 1] == b'\n'
      }
      self.tail = self.tail[start:].to_owned()
    }
  }
  let exceeded = self.total_raw_bytes > self.max_bytes ||
    self.total_decoded_bytes > self.max_bytes ||
    self.total_lines > self.max_lines
  match self.temp_file {
    Some(file) => file.write_bytes(chunk)
    None if exceeded => {
      self.ensure_temp_file()
      guard self.temp_file is Some(file) else {
        abort("temporary file was not created")
      }
      file.write_bytes(chunk)
    }
    None if !chunk.is_empty() => self.raw_chunks.push(chunk)
    None => ()
  }
}

///|
pub fn OutputAccumulator::finish(self : OutputAccumulator) -> Unit raise {
  guard !self.finished else { return }
  self.finished = true
  if !self.pending_utf8.is_empty() {
    let decoded = @utf8.decode_lossy(
      self.pending_utf8,
      ignore_bom=self.decoder_started,
    )
    self.decoder_started = true
    self.pending_utf8 = b""
    let decoded_bytes = @utf8.encode(decoded)
    self.total_decoded_bytes += decoded_bytes.length()
    self.tail = self.tail + decoded_bytes
    let mut newline_count = 0
    let mut last_newline = -1
    for i, byte in decoded_bytes {
      if byte == b'\n' {
        newline_count += 1
        last_newline = i
      }
    }
    if newline_count == 0 {
      self.current_line_bytes += decoded_bytes.length()
      self.has_open_line = true
    } else {
      self.completed_lines += newline_count
      self.current_line_bytes = decoded_bytes.length() - last_newline - 1
      self.has_open_line = self.current_line_bytes > 0
    }
    self.total_lines = self.completed_lines +
      (if self.has_open_line { 1 } else { 0 })
    if self.tail.length() > self.max_rolling_bytes * 2 {
      let mut start = self.tail.length() - self.max_rolling_bytes
      while start < self.tail.length() &&
            (self.tail[start].to_int() & 0xc0) == 0x80 {
        start += 1
      }
      self.tail_starts_at_line_boundary = if start == 0 {
        self.tail_starts_at_line_boundary
      } else {
        self.tail[start - 1] == b'\n'
      }
      self.tail = self.tail[start:].to_owned()
    }
  }
  if self.total_raw_bytes > self.max_bytes ||
    self.total_decoded_bytes > self.max_bytes ||
    self.total_lines > self.max_lines {
    self.ensure_temp_file()
  }
}

///|
pub fn OutputAccumulator::snapshot(
  self : OutputAccumulator,
  persist_if_truncated~ : Bool = false,
) -> OutputSnapshot raise {
  let mut snapshot_bytes = self.tail
  if !self.tail_starts_at_line_boundary {
    match snapshot_bytes.find(b"\n") {
      Some(first_newline) =>
        snapshot_bytes = snapshot_bytes[first_newline + 1:].to_owned()
      None => ()
    }
  }
  let snapshot_text = @utf8.decode(snapshot_bytes)
  let lines : Array[StringView] = if snapshot_text.is_empty() {
    []
  } else {
    snapshot_text.split("\n").to_array()
  }
  if snapshot_text.has_suffix("\n") {
    ignore(lines.pop())
  }
  let snapshot_total_bytes = snapshot_bytes.length()
  let snapshot_total_lines = lines.length()
  let candidate_needs_truncation = snapshot_total_lines > self.max_lines ||
    snapshot_total_bytes > self.max_bytes
  let output_lines : Array[String] = []
  let mut output_bytes_count = 0
  let mut truncated_by : String? = None
  let mut last_line_partial = false
  if candidate_needs_truncation {
    for i = lines.length() - 1
        i >= 0 && output_lines.length() < self.max_lines
        i = i - 1 {
      let line = lines[i]
      let line_bytes = @utf8.encode(line)
      let separator_bytes = if output_lines.is_empty() { 0 } else { 1 }
      if output_bytes_count + line_bytes.length() + separator_bytes >
        self.max_bytes {
        truncated_by = Some("bytes")
        if output_lines.is_empty() {
          let mut start = @cmp.maximum(line_bytes.length() - self.max_bytes, 0)
          while start < line_bytes.length() &&
                (line_bytes[start].to_int() & 0xc0) == 0x80 {
            start += 1
          }
          let partial = @utf8.decode(line_bytes[start:])
          output_lines.push(partial)
          output_bytes_count = line_bytes.length() - start
          last_line_partial = true
        }
        break
      }
      output_lines.push(line.to_owned())
      output_bytes_count += line_bytes.length() + separator_bytes
    }
    output_lines.rev_in_place()
    if output_lines.length() >= self.max_lines &&
      output_bytes_count <= self.max_bytes {
      truncated_by = Some("lines")
    }
  } else {
    for line in lines {
      output_lines.push(line.to_owned())
    }
    output_bytes_count = snapshot_total_bytes
  }
  let content = if candidate_needs_truncation {
    output_lines.join("\n")
  } else {
    snapshot_text
  }
  let truncated = self.total_lines > self.max_lines ||
    self.total_decoded_bytes > self.max_bytes
  if truncated && truncated_by is None {
    truncated_by = Some(
      if self.total_decoded_bytes > self.max_bytes {
        "bytes"
      } else {
        "lines"
      },
    )
  }
  let truncation = TruncationResult::{
    content,
    truncated,
    truncated_by,
    total_lines: self.total_lines,
    total_bytes: self.total_decoded_bytes,
    output_lines: output_lines.length(),
    output_bytes: if candidate_needs_truncation {
      @utf8.encode(content).length()
    } else {
      output_bytes_count
    },
    last_line_partial,
    first_line_exceeds_limit: false,
    max_lines: self.max_lines,
    max_bytes: self.max_bytes,
  }
  if persist_if_truncated && truncated {
    self.ensure_temp_file()
  }
  { content, truncation, full_output_path: self.temp_file_path, }
}

///|
/// Complete output returned by `OutputAccumulator::read_full_output`.
pub(all) struct FullOutput {
  content : String
  truncated : Bool
}

///|
/// Reads the accumulated output up to `max_bytes` (preserving the first and last `max_bytes / 2` bytes around an omission marker when truncated).
pub fn OutputAccumulator::read_full_output(
  self : OutputAccumulator,
  max_bytes : Int32,
) -> FullOutput raise FsError {
  let head_bytes = max_bytes / 2
  let tail_bytes = max_bytes - head_bytes
  match self.temp_file_path {
    None => {
      let mut all = b""
      for chunk in self.raw_chunks {
        all = all + chunk
      }
      if all.length() <= max_bytes {
        return { content: @utf8.decode_lossy(all), truncated: false, }
      }
      head_tail_output(
        all[:head_bytes].to_owned(),
        all[all.length() - tail_bytes:].to_owned(),
        all.length() - head_bytes - tail_bytes,
      )
    }
    Some(path) => {
      let size = file_size(path)
      if size <= max_bytes.to_int64() {
        return {
          content: @utf8.decode_lossy(read_bytes_file(path)),
          truncated: false,
        }
      }
      let head = read_file_at(path, position=0, length=head_bytes)
      let tail = read_file_at(
        path,
        position=size - tail_bytes.to_int64(),
        length=tail_bytes,
      )
      head_tail_output(
        head,
        tail,
        (size - head.length().to_int64() - tail.length().to_int64()).to_int(),
      )
    }
  }
}

///|
fn head_tail_output(head : Bytes, tail : Bytes, omitted : Int32) -> FullOutput {
  let mut head_end = head.length()
  if head_end > 0 {
    let mut index = head_end - 1
    let mut continuation_bytes = 0
    while index >= 0 && continuation_bytes < 3 {
      let byte = head[index].to_int()
      if (byte & 0xc0) != 0x80 {
        break
      }
      continuation_bytes += 1
      index -= 1
    }
    if index >= 0 {
      let leading = head[index].to_int()
      let expected = if leading >= 0xc2 && leading <= 0xdf {
        2
      } else if leading >= 0xe0 && leading <= 0xef {
        3
      } else if leading >= 0xf0 && leading <= 0xf4 {
        4
      } else {
        0
      }
      if expected > head_end - index {
        head_end = index
      }
    }
  }
  let mut tail_start = 0
  while tail_start < tail.length() && (tail[tail_start].to_int() & 0xc0) == 0x80 {
    tail_start += 1
  }
  let head_text = @utf8.decode_lossy(head[:head_end])
  let tail_text = @utf8.decode_lossy(tail[tail_start:])
  {
    content: "\{head_text}\n\n[... \{omitted} bytes omitted ...]\n\n\{tail_text}",
    truncated: true,
  }
}

///|
pub fn OutputAccumulator::close_temp_file(self : OutputAccumulator) -> Unit {
  match self.temp_file {
    None => ()
    Some(file) => {
      self.temp_file = None
      file.close()
    }
  }
}

///|
pub fn OutputAccumulator::get_last_line_bytes(
  self : OutputAccumulator,
) -> Int32 {
  self.current_line_bytes
}

///|
fn OutputAccumulator::ensure_temp_file(
  self : OutputAccumulator,
) -> Unit raise FsError {
  guard self.temp_file_path is None else { return }
  let (path, file) = match self.spill_path {
    Some(path) => (path, create_file(path, allow_existing=true))
    None => create_temp_output_file(self.temp_file_prefix)
  }
  for chunk in self.raw_chunks {
    file.write_bytes(chunk)
  }
  self.raw_chunks.clear()
  self.temp_file_path = Some(path)
  self.temp_file = Some(file)
}

///|
/// Create the full-output file now when it does not exist yet. With
/// `spill_path` set the file lives at that path from the first byte;
/// without it this is a no-op and creation stays lazy at the overflow point.
pub fn OutputAccumulator::materialize(
  self : OutputAccumulator,
) -> Unit raise FsError {
  self.ensure_temp_file()
}

///|
/// Move the full-output spill to `path`, creating the file when output has
/// not spilled yet; later output keeps appending there. Already writing to
/// `path` is a no-op. Raises `FsError` on file failures; the accumulator
/// keeps its previous state when that happens.
pub fn OutputAccumulator::switch_spill_path(
  self : OutputAccumulator,
  path : String,
) -> Unit raise FsError {
  if self.temp_file_path is Some(current) {
    if current == path {
      return
    }
    let bytes = read_bytes_file(current)
    let file = create_file(path, allow_existing=true)
    file.write_bytes(bytes)
    match self.temp_file {
      Some(old) => {
        self.temp_file = None
        old.close()
      }
      None => ()
    }
    self.temp_file = Some(file)
    self.temp_file_path = Some(path)
    remove_file(current) catch {
      _ => ()
    }
    return
  }
  let file = create_file(path, allow_existing=true)
  for chunk in self.raw_chunks {
    file.write_bytes(chunk)
  }
  self.raw_chunks.clear()
  self.temp_file = Some(file)
  self.temp_file_path = Some(path)
}

///|
/// Total raw bytes fed to the accumulator so far.
pub fn OutputAccumulator::raw_byte_count(self : OutputAccumulator) -> Int32 {
  self.total_raw_bytes
}

///|
/// Path of the full-output spill file, when one has been created.
pub fn OutputAccumulator::full_output_path(self : OutputAccumulator) -> String? {
  self.temp_file_path
}

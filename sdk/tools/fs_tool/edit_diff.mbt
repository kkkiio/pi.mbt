///|
/// A line of `content` as a half-open code-unit range, including its line
/// terminator when present.
priv struct LineSpan {
  start : Int32
  end : Int32
}

///|
fn line_spans(content : String) -> Array[LineSpan] {
  let spans : Array[LineSpan] = []
  let n = content.length()
  let mut start = 0
  let mut i = 0
  while i < n {
    if content[i] == '\n' {
      spans.push({ start, end: i + 1, })
      start = i + 1
    }
    i = i + 1
  }
  if start < n {
    spans.push({ start, end: n, })
  }
  spans
}

///|
/// Index of the line containing code-unit `offset`, or -1 when out of range.
fn line_of(spans : Array[LineSpan], offset : Int32) -> Int32 {
  let mut lo = 0
  let mut hi = spans.length()
  while lo < hi {
    let mid = (lo + hi) / 2
    if spans[mid].end <= offset {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  if lo < spans.length() && spans[lo].start <= offset {
    return lo
  }
  -1
}

///|
/// One diff hunk: the base lines `start_line..=end_line` touched by one or
/// more replacements, which are sorted and non-overlapping within the group.
priv struct DiffGroup {
  start_line : Int32
  mut end_line : Int32
  replacements : Array[TextReplacement]
}

///|
fn diff_groups(
  base : String,
  spans : Array[LineSpan],
  replacements : Array[TextReplacement],
) -> Array[DiffGroup] {
  let groups : Array[DiffGroup] = []
  for replacement in replacements {
    let start_line = line_of(spans, replacement.match_index)
    let end_line = line_of(
      spans,
      replacement.match_index + replacement.match_length - 1,
    )
    let last = groups.length() - 1
    if last >= 0 && start_line <= groups[last].end_line {
      let group = groups[last]
      group.end_line = @cmp.maximum(group.end_line, end_line)
      group.replacements.push(replacement)
    } else {
      groups.push({ start_line, end_line, replacements: [replacement], })
    }
  }
  let mut i = 0
  while i < groups.length() {
    extend_group_for_join(base, spans, groups[i])
    if i + 1 < groups.length() && groups[i].end_line >= groups[i + 1].start_line {
      let merged = groups[i]
      let next = groups.remove(i + 1)
      merged.end_line = @cmp.maximum(merged.end_line, next.end_line)
      for replacement in next.replacements {
        merged.replacements.push(replacement)
      }
      continue
    }
    i = i + 1
  }
  groups
}

///|
/// Widen `group` while its replacement result does not end with a line
/// terminator: the following line merges into the edit and belongs to the
/// hunk, and merging with the next group keeps such joins in one hunk.
fn extend_group_for_join(
  base : String,
  spans : Array[LineSpan],
  group : DiffGroup,
) -> Unit {
  while group.end_line + 1 < spans.length() {
    let (_, new_block) = group_blocks(base, spans, group)
    if new_block.has_suffix("\n") {
      break
    }
    group.end_line = group.end_line + 1
  }
}

///|
/// The base lines a group replaces, and the result of applying the group's
/// replacements within them.
fn group_blocks(
  base : String,
  spans : Array[LineSpan],
  group : DiffGroup,
) -> (String, String) {
  let block_start = spans[group.start_line].start
  let block_end = spans[group.end_line].end
  let old_block = base[block_start:block_end].to_owned()
  let new_block = apply_replacements(old_block, group.replacements, block_start)
  (old_block, new_block)
}

///|
/// Unchanged lines of context shown on each side of a change.
const DIFF_CONTEXT_LINES = 4

///|
/// Render the replacements applied to `base` as a line-numbered display diff.
///
/// The diff covers only the changed regions with `DIFF_CONTEXT_LINES` of
/// context on each side, skipping the rest with `...` markers, so its size
/// follows the change instead of the file. Returns the diff text and the
/// 1-based line of the first change in the new file, if any.
fn generate_display_diff(
  base : String,
  replacements : Array[TextReplacement],
) -> (String, Int32?) {
  let spans = line_spans(base)
  let groups = diff_groups(base, spans, replacements)
  let mut total_delta = 0
  let deltas : Array[Int32] = []
  for group in groups {
    let (old_block, new_block) = group_blocks(base, spans, group)
    total_delta = total_delta + count_lf(new_block) - count_lf(old_block)
    deltas.push(total_delta)
  }
  let width = digit_count(
    @cmp.maximum(spans.length(), spans.length() + total_delta),
  )
  let output : Array[String] = []
  let mut first_changed : Int32? = None
  let mut delta_before = 0
  let mut next_line = 0
  for gi, group in groups {
    let gap = group.start_line - next_line
    if gap > 2 * DIFF_CONTEXT_LINES {
      emit_context(
        output,
        base,
        spans,
        next_line,
        next_line + DIFF_CONTEXT_LINES,
        width,
      )
      output.push(" \{" ".repeat(width)} ...")
      emit_context(
        output,
        base,
        spans,
        group.start_line - DIFF_CONTEXT_LINES,
        group.start_line,
        width,
      )
    } else {
      emit_context(output, base, spans, next_line, group.start_line, width)
    }
    let (old_block, new_block) = group_blocks(base, spans, group)
    let old_lines = split_lines(old_block)
    let new_lines = split_lines(new_block)
    let mut prefix = 0
    while prefix < old_lines.length() &&
          prefix < new_lines.length() &&
          old_lines[prefix] == new_lines[prefix] {
      prefix = prefix + 1
    }
    let mut suffix = 0
    while suffix < old_lines.length() - prefix &&
          suffix < new_lines.length() - prefix &&
          old_lines[old_lines.length() - 1 - suffix] ==
          new_lines[new_lines.length() - 1 - suffix] {
      suffix = suffix + 1
    }
    for i in 0..<prefix {
      output.push(
        " \{pad_line_number(group.start_line + i + 1, width)} \{line_text(old_lines[i])}",
      )
    }
    let new_start = group.start_line + delta_before
    if first_changed is None &&
      (
        prefix < old_lines.length() - suffix ||
        prefix < new_lines.length() - suffix
      ) {
      first_changed = Some(new_start + prefix + 1)
    }
    for i in prefix..<(old_lines.length() - suffix) {
      output.push(
        "-\{pad_line_number(group.start_line + i + 1, width)} \{line_text(old_lines[i])}",
      )
    }
    for i in prefix..<(new_lines.length() - suffix) {
      output.push(
        "+\{pad_line_number(new_start + i + 1, width)} \{line_text(new_lines[i])}",
      )
    }
    for i in 0..<suffix {
      output.push(
        " \{pad_line_number(group.start_line + old_lines.length() - suffix + i + 1, width)} \{line_text(old_lines[old_lines.length() - suffix + i])}",
      )
    }
    next_line = group.end_line + 1
    delta_before = deltas[gi]
  }
  let tail = spans.length() - next_line
  if tail > DIFF_CONTEXT_LINES {
    emit_context(
      output,
      base,
      spans,
      next_line,
      next_line + DIFF_CONTEXT_LINES,
      width,
    )
    output.push(" \{" ".repeat(width)} ...")
  } else {
    emit_context(output, base, spans, next_line, spans.length(), width)
  }
  (output.join("\n"), first_changed)
}

///|
/// Emit unchanged base lines `from..<to` as ` <old line number> <line>`
/// entries of a display diff, without their line terminators.
fn emit_context(
  output : Array[String],
  base : String,
  spans : Array[LineSpan],
  from : Int32,
  to : Int32,
  width : Int32,
) -> Unit {
  for i in from..<to {
    let span = spans[i]
    let content_end = if span.end > span.start && base[span.end - 1] == '\n' {
      span.end - 1
    } else {
      span.end
    }
    output.push(
      " \{pad_line_number(i + 1, width)} \{base[span.start:content_end]}",
    )
  }
}

///|
fn count_lf(text : StringView) -> Int32 {
  let mut count = 0
  let mut i = 0
  while i < text.length() {
    if text[i] == '\n' {
      count = count + 1
    }
    i = i + 1
  }
  count
}

///|
/// Split `text` into lines, each keeping its terminating LF so a
/// terminator-only change still counts as a difference; an empty text has no
/// lines.
fn split_lines(text : String) -> Array[String] {
  if text.is_empty() {
    return []
  }
  let lines : Array[String] = []
  let mut start = 0
  let mut i = 0
  while i < text.length() {
    if text[i] == '\n' {
      lines.push(text[start:i + 1].to_owned())
      start = i + 1
    }
    i = i + 1
  }
  if start < text.length() {
    lines.push(text[start:].to_owned())
  }
  lines
}

///|
/// A diff line entry without its terminating LF, for display.
fn line_text(line : String) -> StringView {
  if line.has_suffix("\n") {
    line[:line.length() - 1]
  } else {
    line
  }
}

///|
fn digit_count(n : Int32) -> Int32 {
  let mut digits = 1
  let mut value = n
  while value >= 10 {
    digits = digits + 1
    value = value / 10
  }
  digits
}

///|
fn pad_line_number(number : Int32, width : Int32) -> String {
  let text = number.to_string()
  if text.length() >= width {
    text
  } else {
    "\{" ".repeat(width - text.length())}\{text}"
  }
}

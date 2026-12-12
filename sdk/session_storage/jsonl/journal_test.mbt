///|
struct InterruptedWriter {
  mut bytes_written : Int32
}

///|
impl @io.Writer for InterruptedWriter with fn write_once(self, _, offset~, len~) {
  let _ = (offset, len)
  guard self.bytes_written == 0 else { fail("writer interrupted") }
  self.bytes_written = 1
  1
}

///|
async test "a failed flush preserves the journal's previously visible entries" {
  let writer = { bytes_written: 0, }
  let journal = @jsonl.JsonlSessionJournal(writer, cwd="/workspace")
  ignore(
    journal.append([
      {
        id: "user",
        content: Message(User({ content: [Text("hello")], timestamp: 1, })),
      },
    ]),
  )
  assert_eq(writer.bytes_written, 0)
  let flushed = try {
    ignore(
      journal.append([
        {
          id: "assistant",
          content: Message(
            Assistant(@faux.faux_message([@faux.faux_text("reply")])),
          ),
        },
      ]),
    )
    true
  } catch {
    _ => false
  }
  assert_false(flushed)
  assert_eq(writer.bytes_written, 1)
  assert_eq([ for entry in journal.get_entries() => entry.id ], ["user"])
}

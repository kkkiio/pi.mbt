///|
struct InterruptedWriter {
  mut bytes_written : Int32
  ctrl : @io.BinaryWriterController
}

///|
impl @io.BinaryWriterImpl for InterruptedWriter with fn name(_self) {
  "InterruptedWriter"
}

///|
impl @io.BinaryWriterImpl for InterruptedWriter with fn get_controller(self) {
  self.ctrl
}

///|
impl @io.BinaryWriterImpl for InterruptedWriter with fn raw_write_impl(
  self,
  _bytes,
  offset~,
  len~,
) {
  ignore((offset, len))
  guard self.bytes_written == 0 else { fail("writer interrupted") }
  self.bytes_written = 1
  1
}

///|
impl @io.BinaryWriterImpl for InterruptedWriter with fn flush_partial_data(self) {
  ignore(self)
}

///|
impl @io.BinaryWriter for InterruptedWriter

///|
#warnings("-unused_value")
extend InterruptedWriter with @io.BinaryWriter::{
  write,
  write_reader,
  flush_partial_data,
}

///|
async test "a failed flush preserves the journal's previously visible entries" {
  let writer = { bytes_written: 0, ctrl: @io.BinaryWriterController(), }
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

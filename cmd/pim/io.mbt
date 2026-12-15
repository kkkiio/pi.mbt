///|
/// Writes one message line to stdout.
pub async fn write_stdout(message : String) -> Unit {
  @stdio.stdout.write(@utf8.encode(message + "\n")) catch {
    _ => ()
  }
}

///|
/// Writes one diagnostic line to stderr.
pub async fn write_stderr(message : String) -> Unit {
  @stdio.stderr.write(@utf8.encode(message + "\n")) catch {
    _ => ()
  }
}

///|
/// Flushes queued output before exit.
pub fn flush_output() -> Unit {
  ()
}

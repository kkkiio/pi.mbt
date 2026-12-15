///|
fn join_output_path(base : String, name : String) -> String {
  if base.has_suffix("/") {
    "\{base}\{name}"
  } else {
    "\{base}/\{name}"
  }
}

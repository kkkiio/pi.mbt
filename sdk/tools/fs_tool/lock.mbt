///|
/// Per-path mutexes for workspace file mutations, so parallel tool calls
/// cannot interleave read-modify-write cycles on the same file.
let file_locks : Map[String, @async.Mutex] = Map([])

///|
/// The mutex guarding `path`, creating it on first use.
fn file_lock(path : String) -> @async.Mutex {
  match file_locks.get(path) {
    Some(lock) => lock
    None => {
      let lock = @async.Mutex()
      file_locks[path] = lock
      lock
    }
  }
}

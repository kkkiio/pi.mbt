///|
using @fs {type File}

///|
async fn read_bytes(path : String) -> Bytes {
  @fs.read_binary(path)
}

///|
async fn list_names(dir : String) -> Array[String] {
  if @fs.exists(dir) {
    @fs.readdir(dir, include_hidden=true)
  } else {
    []
  }
}

///|
async fn open_file(path : String, existing : Bool) -> File {
  @fs.open(
    path,
    mode=WriteOnly,
    append=existing,
    create_mode=if existing { OpenExisting } else { CreateNew },
    permission=0o600,
  )
}

///|
async fn write_file_chunk(
  file : File,
  bytes : Bytes,
  offset : Int32,
  len : Int32,
) -> Int32 {
  file.write(bytes[offset:offset + len]) catch {
    _ => fail("failed to write session journal")
  }
  len
}

///|
async fn replace_file(path : String, bytes : Bytes) -> Unit {
  let temp = "\{path}.tmp-\{@random.Rand().uint64()}"
  let file = @fs.create(temp, permission=0o600)
  errdefer (@fs.remove(temp, allow_missing=true) catch { _ => () })
  {
    defer file.close()
    file.write(bytes)
  }
  @fs.rename(temp, path, replace=true)
}

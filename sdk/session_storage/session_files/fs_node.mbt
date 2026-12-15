///|
using @xfs {type File}

///|
#warnings("-unused_async")
async fn read_bytes(path : String) -> Bytes {
  @xfs.read_file(path)
}

///|
#warnings("-unused_async")
async fn open_file(path : String, existing : Bool) -> File {
  @xfs.open(
    path,
    mode=WriteOnly,
    append=existing,
    create_mode=if existing { OpenExisting } else { CreateNew },
    permission=0o600,
  )
}

///|
#warnings("-unused_async")
async fn write_file_chunk(
  file : File,
  bytes : Bytes,
  offset : Int32,
  len : Int32,
) -> Int32 {
  file.write_once(bytes, offset~, len~)
}

///|
#module("node:fs")
extern "js" fn rename_sync(src : String, dest : String) -> Unit = "renameSync"

///|
extern "js" fn try_rename(
  rename : (String, String) -> Unit,
  src : String,
  dest : String,
) -> String =
  #| (rename, src, dest) => {
  #|   try {
  #|     rename(src, dest);
  #|     return "";
  #|   } catch (error) {
  #|     return String(error);
  #|   }
  #| }

///|
#warnings("-unused_async")
async fn replace_file(path : String, bytes : Bytes) -> Unit {
  let temp = "\{path}.tmp-\{@random.Rand().uint64()}"
  let file = @xfs.create(temp, permission=0o600)
  errdefer (@xfs.remove_file(temp) catch { _ => () })
  {
    defer file.close()
    file.write(bytes[:])
  }
  let failure = try_rename(rename_sync, temp, path)
  guard failure.is_empty() else { fail(failure) }
}

///|
/// Writes `content` to `path` through a sibling temporary file and an atomic rename.
/// - `path`: destination file; its parent directory must exist.
/// - `content`: UTF-8 text to write.
/// - `permission`: mode for the new file (default 0o600).
/// - Raises `FsError` on create, write, sync, or rename failure; the old
///   destination stays intact when a step before the rename fails.
pub async fn write_text_file_atomic(
  path : String,
  content : String,
  permission~ : Int32 = 0o600,
) -> Unit raise FsError {
  let temp = "\{path}.tmp-\{@random.Rand().uint64()}"
  let file = @fs.create(temp, allow_existing=false, permission~) catch {
    error => raise FsError("cannot create temporary file \{temp}: \{error}")
  }
  errdefer (@fs.remove(temp, allow_missing=true) catch { _ => () })
  {
    defer file.close()
    file.write(@utf8.encode(content)) catch {
      _ => raise FsError("cannot write temporary file \{temp}")
    }
    file.sync() catch {
      error => raise FsError("cannot sync temporary file \{temp}: \{error}")
    }
  }
  @fs.rename(temp, path, replace=true) catch {
    error => raise FsError("cannot replace \{path}: \{error}")
  }
}

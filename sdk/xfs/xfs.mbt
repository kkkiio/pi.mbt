///|
#derive(Debug)
pub(all) suberror FsError {
  FsError(String)
}

///|
pub extend FsError with @debug.Debug::{to_repr}

///|
pub impl Show for FsError with fn output(self, logger) {
  let FsError(message) = self
  logger.write_string(message)
}

///|
pub extend FsError with Show::{to_string, output}

///|
fn as_fs_error(err : Error) -> FsError {
  match err {
    @std_fs.IOError(message) => FsError(message)
    _ => FsError(err.to_string())
  }
}

///|
fn join_path(base : String, name : String) -> String {
  if base.is_empty() || base == "/" {
    "/\{name}"
  } else if base.has_suffix("/") {
    "\{base}\{name}"
  } else {
    "\{base}/\{name}"
  }
}

///|
fn parent_path(path : String) -> String {
  let trimmed = if path.length() > 1 && path.has_suffix("/") {
    path[:path.length() - 1].to_owned()
  } else {
    path
  }
  match trimmed.rev_split_once("/") {
    None => ""
    Some(("", _)) => "/"
    Some((parent, _)) => parent.to_owned()
  }
}

///|
/// Returns the current user's home directory.
pub fn home_dir() -> String {
  match @env.get_env_var("HOME") {
    Some(home) if !home.is_empty() => home
    _ =>
      match @env.get_env_var("USERPROFILE") {
        Some(home) if !home.is_empty() => home
        _ => "."
      }
  }
}

///|
/// Returns whether `path` exists.
pub fn path_exists(path : String) -> Bool {
  @std_fs.path_exists(path)
}

///|
/// Returns whether `path` exists and is a regular file.
pub fn is_regular_file(path : String) -> Bool {
  if !path_exists(path) {
    return false
  }
  @std_fs.is_file(path) catch {
    _ => false
  }
}

///|
/// Reads a file as strict UTF-8 text; raises `FsError` on I/O failure or invalid UTF-8.
pub fn read_text_file(path : String) -> String raise FsError {
  let bytes = read_bytes_file(path)
  @utf8.decode(bytes) catch {
    _ => raise FsError("invalid UTF-8 in \{path}")
  }
}

///|
/// Reads a file as raw bytes.
pub fn read_bytes_file(path : String) -> Bytes raise FsError {
  @std_fs.read_file_to_bytes(path) catch {
    err => raise as_fs_error(err)
  }
}

///|
/// Reads up to `length` bytes of `path` starting at byte `position`.
pub fn read_file_at(
  path : String,
  position~ : Int64,
  length~ : Int32,
) -> Bytes raise FsError {
  if length <= 0 {
    return b""
  }
  let file = @std_fs.open(path, mode=ReadOnly, create_mode=OpenExisting) catch {
    err => raise as_fs_error(err)
  }
  defer file.close()
  let buf = FixedArray::make(length, b'\x00')
  let n = file.read_into_at(buf.mut_view(), position~) catch {
    err => raise as_fs_error(err)
  }
  Bytes::from_array(buf[:n])
}

///|
/// Returns the byte size of `path`.
pub fn file_size(path : String) -> Int64 raise FsError {
  @std_fs.file_size(path) catch {
    err => raise as_fs_error(err)
  }
}

///|
/// Writes `data` to `path`, replacing any existing file.
pub fn write_bytes_file(path : String, data : Bytes) -> Unit raise FsError {
  @std_fs.write_bytes_to_file(path, data) catch {
    err => raise as_fs_error(err)
  }
}

///|
/// Lists entry names in directory `path`.
pub fn read_dir(path : String) -> FixedArray[String] raise FsError {
  if !path_exists(path) {
    raise FsError("No such file or directory: \{path}")
  }
  let names = @std_fs.read_dir(path) catch { err => raise as_fs_error(err) }
  let out = FixedArray::make(names.length(), "")
  for i, name in names {
    out[i] = name
  }
  out
}

///|
fn mkdir_all(path : String) -> Unit raise FsError {
  if path.is_empty() || path == "/" {
    return
  }
  if @std_fs.path_exists(path) {
    let is_dir = @std_fs.is_dir(path) catch { _ => false }
    if is_dir {
      return
    }
    raise FsError("\{path} exists and is not a directory")
  }
  let parent = parent_path(path)
  if !parent.is_empty() && parent != path {
    mkdir_all(parent)
  }
  @std_fs.create_dir(path) catch {
    err => raise as_fs_error(err)
  }
}

///|
/// Creates directory `path` and any missing parent directories.
pub fn create_dir(path : String) -> Unit raise FsError {
  mkdir_all(path)
}

///|
/// Removes file `path`.
pub fn remove_file(path : String) -> Unit raise FsError {
  @std_fs.remove_file(path) catch {
    err => raise as_fs_error(err)
  }
}

///|
fn remove_tree(path : String) -> Unit raise FsError {
  let is_dir = @std_fs.is_dir(path) catch { _ => false }
  if is_dir {
    let entries = @std_fs.read_dir(path) catch { err => raise as_fs_error(err) }
    for entry in entries {
      remove_tree(join_path(path, entry))
    }
    @std_fs.remove_dir(path) catch {
      err => raise as_fs_error(err)
    }
  } else {
    @std_fs.remove_file(path) catch {
      err => raise as_fs_error(err)
    }
  }
}

///|
/// Recursively removes directory `path`.
pub fn remove_dir(path : String) -> Unit raise FsError {
  if !@std_fs.path_exists(path) {
    return
  }
  remove_tree(path)
}

///|
/// Creates a temporary directory under the system temp dir with `prefix` (mode 0700) and returns its path.
pub fn create_temp_dir(prefix : String) -> String raise FsError {
  let base = match @env.get_env_var("TMPDIR") {
    Some(dir) if !dir.is_empty() => dir
    _ => "/tmp"
  }
  let rand = @random.Rand()
  for _ in 0..<100 {
    let name = "\{prefix}\{@env.now()}-\{rand.uint64()}"
    let path = join_path(base, name)
    if !@std_fs.path_exists(path) {
      @std_fs.create_dir(path) catch {
        err => raise as_fs_error(err)
      }
      return path
    }
  }
  raise FsError("failed to create a unique temporary directory under \{base}")
}

///|
/// File handle opened for sequential writes.
pub struct FsFile {
  priv file : @std_fs.File
  priv ctrl : @io.BinaryWriterController
}

///|
/// Opens `path` for writing; fails when `allow_existing` is `false` and `path` already exists.
pub fn create_file(
  path : String,
  allow_existing~ : Bool = false,
  permission~ : Int32 = 0o600,
) -> FsFile raise FsError {
  let file = @std_fs.create(path, allow_existing~, permission~) catch {
    err => raise as_fs_error(err)
  }
  { file, ctrl: @io.BinaryWriterController(), }
}

///|
/// Writes `data` at the current file position.
pub fn FsFile::write_bytes(self : FsFile, data : Bytes) -> Unit raise FsError {
  self.file.write(data) catch {
    err => raise as_fs_error(err)
  }
}

///|
pub impl @io.BinaryWriter for FsFile

///|
impl @io.BinaryWriterImpl for FsFile with fn name(_self) {
  "FsFile"
}

///|
impl @io.BinaryWriterImpl for FsFile with fn get_controller(self) {
  self.ctrl
}

///|
impl @io.BinaryWriterImpl for FsFile with fn raw_write_impl(
  self,
  bytes,
  offset~,
  len~,
) {
  self.write_bytes(bytes[offset:offset + len].to_owned()) catch {
    err => fail(err.to_string())
  }
  len
}

///|
impl @io.BinaryWriterImpl for FsFile with fn flush_partial_data(self) {
  ignore(self)
}

///|
pub extend FsFile with @io.BinaryWriter::{
  write,
  write_reader,
  flush_partial_data,
}

///|
/// Closes the file descriptor.
pub fn FsFile::close(self : FsFile) -> Unit {
  self.file.close()
}

///|
/// Opens `path` for appending, creating it if absent without truncating existing content.
pub fn open_append_file(
  path : String,
  permission~ : Int32 = 0o600,
) -> FsFile raise FsError {
  let file = @std_fs.open(
    path,
    mode=WriteOnly,
    create_mode=OpenOrCreate,
    append=true,
    permission~,
  ) catch {
    err => raise as_fs_error(err)
  }
  { file, ctrl: @io.BinaryWriterController(), }
}

///|
/// Lazily opened file that defers creating or opening `path` until the first write.
pub struct LazyFile {
  path : String
  append : Bool
  permission : Int32
  mut file : FsFile?
  priv ctrl : @io.BinaryWriterController
}

///|
/// Creates a `LazyFile` at `path` (exclusive creation when `append=false`, append mode when `append=true`).
pub fn open_lazy_file(
  path : String,
  append~ : Bool = false,
  permission~ : Int32 = 0o600,
) -> LazyFile {
  { path, append, permission, file: None, ctrl: @io.BinaryWriterController(), }
}

///|
fn LazyFile::ensure_open(self : LazyFile) -> FsFile raise FsError {
  match self.file {
    Some(file) => file
    None => {
      let file = if self.append {
        open_append_file(self.path, permission=self.permission)
      } else {
        create_file(self.path, permission=self.permission)
      }
      self.file = Some(file)
      file
    }
  }
}

///|
/// Closes the underlying file if it was opened.
pub fn LazyFile::close(self : LazyFile) -> Unit {
  match self.file {
    Some(file) => file.close()
    None => ()
  }
  self.file = None
}

///|
pub impl @io.BinaryWriter for LazyFile

///|
impl @io.BinaryWriterImpl for LazyFile with fn name(_self) {
  "LazyFile"
}

///|
impl @io.BinaryWriterImpl for LazyFile with fn get_controller(self) {
  self.ctrl
}

///|
impl @io.BinaryWriterImpl for LazyFile with fn raw_write_impl(
  self,
  bytes,
  offset~,
  len~,
) {
  let file = self.ensure_open() catch { err => fail(err.to_string()) }
  file.write_bytes(bytes[offset:offset + len].to_owned()) catch {
    err => fail(err.to_string())
  }
  len
}

///|
impl @io.BinaryWriterImpl for LazyFile with fn flush_partial_data(self) {
  ignore(self)
}

///|
pub extend LazyFile with @io.BinaryWriter::{
  write,
  write_reader,
  flush_partial_data,
}

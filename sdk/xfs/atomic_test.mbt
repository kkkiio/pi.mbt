///|
async test "write_text_file_atomic creates and replaces a file" {
  let dir = @xfs.create_temp_dir("pim-xfs-atomic-")
  defer (@xfs.remove_dir(dir) catch { _ => () })
  let path = "\{dir}/auth.json"
  @xfs.write_text_file_atomic(path, "first")
  assert_eq(@xfs.read_text_file(path), "first")
  @xfs.write_text_file_atomic(path, "second")
  assert_eq(@xfs.read_text_file(path), "second")
  let entries = @xfs.read_dir(dir)
  assert_eq(entries.length(), 1)
  assert_eq(entries[0], "auth.json")
}

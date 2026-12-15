-- The caller chooses two sibling directories. Only the service knows
-- which session may publish. Both have exactly the same client type.
type Directories = rec input std.fs.Session, output std.fs.Session

fn main = {
  use std.fs
  let _, inbox = endpoint Directories
  var dirs = try recv inbox
  let input = ref dirs.input
  let output = ref dirs.output
  let set = fs_moves.reader input "set"
  let sample = fs_moves.reader input "set/sample"
  var bytes = arr 4 byte
  let status, n = fs.read input sample.file 0 bytes
  assert status == fs.Ok && n == 4
  assert (fs.lookup input 1).status == fs.Missing
  assert (fs.lookup output sample.info.file).status == fs.Missing
  assert (fs.info output sample.file).status == fs.Stale
  assert (fs.open output "../input/set/sample" fs.WRITE (fs.any ())).status == fs.Invalid
  assert (fs.open input "set/sample" fs.WRITE (fs.any ())).status == fs.Denied
  assert (fs.openat input set.file "new" (fs.WRITE + fs.EXCLUSIVE) (fs.any ())).status == fs.Denied
  assert (fs.open input "set/sample" fs.EDIT_INFO (fs.any ())).status == fs.Denied
  let metadata = fs.call input { op = fs.SETINFO, file = sample.file, path = "other" }
  assert metadata.status == fs.Denied
  assert (fs.move input sample set "gone" 0 (fs_client.id 1)).status == fs.Denied
  assert (fs.delete input sample.file (fs_client.id 2)).status == fs.Denied
  assert (fs.copyat input sample set "copy" 0 (fs_client.id 3)).status == fs.Denied
  let results = fs_moves.reader output "run"
  assert (fs.copybetween output results input set "copy" 0 (fs_client.id 4)).status == fs.Denied
  let imported = fs.call input { op = fs.COPY_IMPORT, file = set.file, request = fs_client.id 5 }
  assert imported.status == fs.Denied
  let exported = fs.copybetween input sample output results "sample" 0 (fs_client.id 6)
  assert exported.status == fs.Ok
  let writer = fs_client.opened output "run/model" fs.WRITE (fs.any ())
  let denied, count = fs.write input writer 0 "x"
  assert denied == fs.Denied && count == 0
  assert (fs.close input writer 0 (fs_client.id 7)).status == fs.Denied
  assert (fs.close input writer fs.SYNC (fs_client.id 8)).status == fs.Denied
  var sum = 0
  for b in bytes { sum = sum + int b }
  var model = arr 1 byte
  model[0] = byte (sum / n)
  fs_client.put output writer 0 model
  let saved = fs_client.closeok output writer fs.SYNC 9
  assert (fs.lookup input saved.file).status == fs.Missing
  fs_namespace.release input sample.file
  fs_namespace.release input set.file
  fs_namespace.release output results.file
}

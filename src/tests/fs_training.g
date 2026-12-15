-- Give a separately compiled trainer only the two approved sessions.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let seeded = fs.recover s (fs_client.id 501)
  if seeded.status == fs.Missing then {
    fs_client.save (ref s) "input/set/sample" "1357" 501
    fs_client.save (ref s) "output/run" "" 502
  } else assert seeded.status == fs.Ok
  let input = fs_moves.reader (ref s) "input"
  let output = fs_moves.reader (ref s) "output"
  let status, grant = fs.readonly (ref root) input.info.file
  assert status == fs.Ok
  var reader = try grant
  if seeded.status == fs.Missing then {
    let results = fs_namespace.delegated (ref root) output.info.file
    let senddirs, inbox = channel fs_trainer.Directories 1
    try send senddirs fs_trainer.Directories { reader, results }
    drop senddirs
    let child = try spawn prog fs_trainer.main inbox
    assert try await child == 0
    var writer = fs_namespace.delegated (ref root) input.info.file
    fs_client.save (ref writer) "next" "ok" 10
  } else {
    let listing = fs_moves.listing (ref reader) (fs.any ())
    let entry = fs_namespace.entry (ref reader) listing "next"
    fs_client.reads (ref reader) entry.file "ok"
    fs_namespace.release (ref reader) entry.file
    fs_namespace.release (ref reader) listing
    assert (fs.open reader "next" fs.WRITE (fs.any ())).status == fs.Denied
    for i in 1..9 { assert (fs.recover reader (fs_client.id (u64 i))).status == fs.Missing }
  }
  fs_client.body (ref s) "input/set/sample" "1357"
  fs_client.body (ref s) "output/run/sample" "1357"
  fs_client.body (ref s) "output/run/model" "4"
  if seeded.status == fs.Missing then print "fs: trainer saved model from read-only input\n" else print "fs: reopened training grants and model\n"
}

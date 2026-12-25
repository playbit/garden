-- Give a separately compiled trainer only the two approved sessions.
-- Replace a grandchild after admission and before the first open.
-- The input directory itself has the same revision in both views.
fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let seeded = fs.recover s (fs_client.id 501)
  if seeded.status == fs.Missing then {
    fs_client.save (ref s) "input/set/sample" "1357" 501
    fs_client.save (ref s) "output/run" "" 502
  } else assert seeded.status == fs.Ok
  let input = fs_moves.reader (ref s) "input"
  let output = fs_moves.reader (ref s) "output"
  if seeded.status == fs.Missing then {
    let status, grant = fs.snapshot (ref root) input.info.file
    assert status == fs.Ok
    var reader = try grant
    let changed = fs_client.save (ref s) "input/set/sample" "9999" 503
    let fresh = fs.lookup s input.info.file
    assert fresh.status == fs.Ok && fs.same fresh.info.revision input.info.revision
    fs_namespace.release (ref s) fresh.file
    let again = fs.call (ref reader) { op = fs.SNAPSHOT }
    let late = fs.call (ref s) { op = fs.SNAPSHOT }
    assert again.status == fs.Denied && late.status == fs.Denied
    let prior = fs.lookup reader changed.file
    assert prior.status == fs.Ok && !fs.same prior.info.revision changed.revision
    let checked, head = fs.head reader prior.file 0
    assert checked == fs.Ok && sys.fs.blobs.same head.blob prior.info.blob
    fs_client.reads (ref reader) prior.file "1357"
    fs_namespace.release (ref reader) prior.file
    assert (fs.recover reader (fs_client.id 503)).status == fs.Denied
    assert (fs.refs reader changed.blob).status == fs.Denied
    assert fs.wait reader (fs_aliases.reference changed) prior.info.revision == fs.Denied
    let results = fs_namespace.delegated (ref root) output.info.file
    let child = try spawn prog fs_trainer.main fs_trainer.Directories { reader, results }
    assert try await child == 0
    var writer = fs_namespace.delegated (ref root) input.info.file
    fs_client.save (ref writer) "next" "ok" 10
  } else {
    let status, grant = fs.readonly (ref root) input.info.file
    assert status == fs.Ok
    var reader = try grant
    let listing = fs_moves.listing (ref reader) (fs.any ())
    let entry = fs_namespace.entry (ref reader) listing "next"
    fs_client.reads (ref reader) entry.file "ok"
    fs_namespace.release (ref reader) entry.file
    fs_namespace.release (ref reader) listing
    assert (fs.open reader "next" fs.WRITE (fs.any ())).status == fs.Denied
    for i in 1..9 { assert (fs.recover reader (fs_client.id (u64 i))).status == fs.Missing }
  }
  fs_client.body (ref s) "input/set/sample" "9999"
  fs_client.body (ref s) "output/run/sample" "1357"
  fs_client.body (ref s) "output/run/model" "4"
  if seeded.status == fs.Missing then print "fs: trainer saved model from read-only input\n" else print "fs: reopened training grants and model\n"
}

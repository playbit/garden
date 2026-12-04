-- An ordinary root client on the rebooted disk. Identity lookup, pinned
-- heads and reverse lookup must describe the same bytes as the path.
fn checkedbody -> std.fs.BlobInfo = std.fs.blobinfo 7 0 1701000000123 (sha256 "checked")

fn main = {
  use std.fs sys.fs.blobs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  let ready, session = fs.session (ref root)
  if ready == fs.Damaged then {
    print "epoch: damaged archive refused\n"
    return
  }
  assert ready == fs.Ok
  var s = try session
  let report = fs.open s "report" fs.READ (fs.any ())
  if report.status == fs.Damaged then {
    assert (fs.lookup s 2).status == fs.Damaged && (fs.list s (fs.any ())).status == fs.Damaged
    assert (fs.open s "report" fs.WRITE (fs.any ())).status == fs.Conflict
    print "epoch: damaged membership fenced\n"
    return
  }
  if report.status == fs.Missing then {
    print "epoch: genesis root\n"
    return
  }
  if report.status == fs.Unavailable then {
    let grant, _ = fs.subtree (ref root) 2
    assert grant == fs.Unavailable
    assert (fs.list s (fs.any ())).status == fs.Unavailable
    assert (fs.open s "report" fs.WRITE (fs.any ())).status == fs.Conflict
    print "epoch: current view fenced\n"
    return
  }
  assert report.status == fs.Ok && report.info.file == 2
  let original = fs.lookup s 2
  assert original.status == fs.Ok && fs.same report.info.revision original.info.revision
  let got = fs.call s fs.Request { op = fs.GET, file = original.file, count = 32 }
  assert got.status == fs.Ok
  let text = got.data[0..got.count]
  for i in 0..4 {
    let name = if i == 0 then "draft" else if i == 1 then "field notes" else if i == 2 then "final" else "checked"
    let blob = sha256 (if i == 3 then checkedbody () else fsresolver.epochs.descriptor name)
    fsrefs.members (ref s) blob (if blobs.same name text then 2 else 0) 0 0 0
  }
  let status, body = fs.head s report.file 0
  assert status == fs.Ok && blobs.same body.descriptor report.info.descriptor
  let end, _ = fs.head s report.file 1
  assert end == fs.End
  let rev = report.info.revision
  print "epoch: file 2 " text " revision " rev.epoch[0] "." rev.epoch[1] "." rev.serial "\n"
  if blobs.same text "checked" then {
    let saved = fs.recover s (fsclient.id 93)
    assert saved.status == fs.Ok && fs.same saved.info.revision rev && blobs.same saved.info.blob report.info.blob
    print "epoch: fresh close receipt recovered\n"
  }
}

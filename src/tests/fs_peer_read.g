fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var t = fs_namespace.delegated (ref root) 100
  let common = fs.lookup t 100
  assert common.status == fs.Ok
  fs_client.reads (ref t) common.file "common"
  let l = fs.recover t (fs_client.id 11)
  let r = fs.recover t (fs_client.id 21)
  if l.status == fs.Ok && r.status == fs.Ok then {
    let bundle = fs.open t "bundle" fs.READ (fs.any ())
    let report = fs.open t "Drafts/report" fs.READ (fs.any ())
    assert bundle.status == fs.Ok && report.status == fs.Unavailable || bundle.status == fs.Unavailable && report.status == fs.Ok
    if bundle.status == fs.Ok then fs_client.reads (ref t) bundle.file "bundle" else fs_client.reads (ref t) report.file "right report"
    assert (fs.open t "bundle/external" fs.READ (fs.any ())).status == fs.Denied
    print "fspeer: retained and unavailable bodies, offline external alias verified\n"
  }
  if (fs.recover t (fs_client.id 18)).status == fs.Ok && (fs.recover t (fs_client.id 27)).status == fs.Ok then {
    let chosen = fs_aliases.inspect (ref t) common.file "body"
    fs_refs.members (ref t) chosen.info.blob 106 107 112 0
    let own = fs_atomic.saved (ref t) 40
    fs_refs.members (ref t) own.blob 111 0 0 0
    fs_namespace.release (ref t) chosen.file
  }
  fs_namespace.release (ref t) common.file
  print "fspeer: inspected\n"
}

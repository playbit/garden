-- What each writer made says that its work is here: its receipts are only
-- on its own disk. The first saves are the bundle 1000 and the text of the
-- report 102, the last ones an alias on 111 and the child 2001 beneath it.
fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var t = fs_namespace.delegated (ref root) 100
  let common = fs.lookup t 100
  assert common.status == fs.Ok
  fs_client.reads (ref t) common.file "common"
  let left = fs.lookup t 1000
  let right = fs.lookup t 102
  if left.status == fs.Ok && right.status == fs.Ok && load int right.info.descriptor 8 == "right report".len then {
    let bundle = fs.open t "bundle" fs.READ (fs.any ())
    let report = fs.open t "Drafts/report" fs.READ (fs.any ())
    assert bundle.status == fs.Ok && report.status == fs.Ok
    fs_client.reads (ref t) bundle.file "bundle"
    fs_client.reads (ref t) report.file "right report"
    assert (fs.open t "bundle/external" fs.READ (fs.any ())).status == fs.Denied
    print "fspeer: both writers' bodies, offline external alias verified\n"
  }
  let link = fs.lookup t 111
  let linked = if let _ = link.info.alias then link.status == fs.Ok else false
  if linked && (fs.lookup t 2001).status == fs.Ok then {
    let chosen = fs_aliases.inspect (ref t) common.file "body"
    fs_refs.members (ref t) chosen.info.blob 106 107 112 0
    let own = fs_atomic.saved (ref t) 40
    fs_refs.members (ref t) own.blob 111 0 0 0
    print "fspeer: both writers' last saves verified\n"
    fs_namespace.release (ref t) chosen.file
  }
  fs_namespace.release (ref t) common.file
  print "fspeer: inspected\n"
}

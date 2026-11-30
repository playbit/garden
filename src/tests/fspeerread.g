fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var t = fsnamespace.delegated (ref root) 100
  let common = fs.lookup t 100
  assert common.status == fs.Ok
  fsclient.reads (ref t) common.file "common"
  let l = fs.recover t (fsclient.id 11)
  let r = fs.recover t (fsclient.id 21)
  if l.status == fs.Ok && r.status == fs.Ok then {
    let bundle = fs.open t "bundle" fs.READ (fs.any ())
    let report = fs.open t "Drafts/report" fs.READ (fs.any ())
    assert bundle.status == fs.Ok && report.status == fs.Unavailable || bundle.status == fs.Unavailable && report.status == fs.Ok
    if bundle.status == fs.Ok then fsclient.reads (ref t) bundle.file "bundle" else fsclient.reads (ref t) report.file "right report"
    assert (fs.open t "bundle/external" fs.READ (fs.any ())).status == fs.Denied
    if (fs.recover t (fsclient.id 14)).status == fs.Ok then {
      let check = fs.result (fs.call t fs.Request { op = fs.VERIFY_SAVE, request = fsclient.id 14 })
      assert check.status == fs.Missing
      if bundle.status == fs.Unavailable then {
        let complete = fs.result (fs.call t fs.Request { op = fs.COMPLETE_SAVE, request = fsclient.id 14 })
        assert complete.status == fs.Missing
      }
      print "fspeer: save receipt recovered without an editor pin\n"
    }
    print "fspeer: retained and unavailable bodies, offline external alias verified\n"
  }
  if (fs.recover t (fsclient.id 18)).status == fs.Ok && (fs.recover t (fsclient.id 27)).status == fs.Ok then {
    let chosen = fsaliases.inspect (ref t) common.file "body"
    fsrefs.members (ref t) chosen.info.blob 106 107 112 0
    let own = fsatomic.saved (ref t) 40
    fsrefs.members (ref t) own.blob 111 0 0 0
    fsnamespace.release (ref t) chosen.file
  }
  fsnamespace.release (ref t) common.file
  print "fspeer: inspected\n"
}

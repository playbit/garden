-- A fresh reader sees the real owner's file and can never create a sibling.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  let status, grant = fs.session root
  assert status == fs.Ok
  var s = try grant
  let list = fs.list s (fs.any ())
  assert list.status == fs.Ok
  let file = fs.next s list.file
  let name = "owner's first note"
  assert file.status == fs.Ok && file.info.file == 1000 && sys.fs.blobs.same file.data[0..file.count] name
  let end = fs.next s list.file
  assert end.status == fs.End
  assert (fs.open s "other" fs.WRITE (fs.any ())).status == fs.Denied
  let opened = fs.open s name fs.READ (fs.any ())
  if opened.status == fs.Unavailable then {
    print "first reader: signed note present, bytes unavailable offline\n"
    return
  }
  assert opened.status == fs.Ok
  fsclient.reads s opened.file "Retained bytes from the owner's private filesystem."
  print "first reader: verified founder's note, writes denied\n"
}

fn recovered = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  let ready, offered = fs.session root
  assert ready == fs.Ok
  var s = try offered
  fsclient.body s "owner's first note" "Retained bytes from the owner's private filesystem."
  fsclient.body s "before replacement" "Saved while the original reader was enrolled."
  assert (fs.open s "unauthorized" fs.WRITE (fs.any ())).status == fs.Denied
  print "replacement: verified files from both earlier epochs\n"
}

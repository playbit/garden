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
  let name = "owner's first note"
  var found = false
  for _ in 0..4 {
    let file = fs.next s list.file
    assert file.status == fs.Ok
    if file.info.file == 1000 then found = sys.fs.blobs.same file.data[0..file.count] name
  }
  assert found
  let end = fs.next s list.file
  assert end.status == fs.End
  assert (fs.open s "other" fs.WRITE (fs.any ())).status == fs.Denied
  let opened = fs.open s name fs.READ (fs.any ())
  if opened.status == fs.Unavailable then {
    print "first reader: signed note present, bytes unavailable offline\n"
    return
  }
  assert opened.status == fs.Ok
  fs_client.reads s opened.file "Retained bytes from the owner's private filesystem."
  print "first reader: verified founder's note, writes denied\n"
}

fn recovered = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  let ready, offered = fs.session root
  assert ready == fs.Ok
  var s = try offered
  fs_client.body s "owner's first note" "Retained bytes from the owner's private filesystem."
  fs_client.body s "history a" "First saved entry"
  fs_client.body s "history b" "Second saved entry"
  fs_client.body s "history c" "Third saved entry"
  fs_client.body s "before replacement" "Saved while the original reader was enrolled."
  assert (fs.open s "unauthorized" fs.WRITE (fs.any ())).status == fs.Denied
  print "replacement: verified files from both earlier epochs\n"
}

-- A joined source begins with signed namespace metadata and no local bodies.
fn copyfolder = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var source = fs_client.connected root
  let status, grant = fs.subtree root (-1)
  assert status == fs.Ok
  var dest = try grant
  let existing = fs.open dest "snapshot" fs.READ (fs.any ())
  if existing.status == fs.Missing then {
    fs_client.save dest "snapshot" "previous binding" 21
  } else {
    assert existing.status == fs.Ok
    fs_client.reads dest existing.file "previous binding"
    assert (fs.close dest existing.file 0 (fs_client.noid ())).status == fs.Ok
  }
  let directory = fs.lookup source 1
  let parent = fs.lookup dest 1
  let copied = fs.copybetween source directory dest parent "snapshot" 0 (fs_client.id 22)
  if copied.status == fs.Unavailable then {
    fs_client.body dest "snapshot" "previous binding"
    assert (fs.recover dest (fs_client.id 22)).status == fs.Missing
    print "copy: unavailable source preserved the destination\n"
    return
  }
  assert copied.status == fs.Ok
  fs_client.body dest "snapshot/owner's first note" "Retained bytes from the owner's private filesystem."
  fs_client.body dest "snapshot/history c" "Third saved entry"
  print "copy: opened previously cold descendants on the destination\n"
}

-- These birth records use the same mount and generation for multiple File IDs.
-- Save against the token from the actual alias read, then retarget it between
-- that read and the conditional open. Repeat the cases after archive replay.
fn exercise s ref std.fs.Session, link str, first str, next str, bytes str, gen u64, seq u64, mode int = {
  use std.fs
  let a = fs_moves.reader s first
  let b = fs_moves.reader s next
  assert a.info.file != b.info.file && !fs.same a.info.revision b.info.revision
  let installed = fs_aliases.metadata s link mode (fs_aliases.target a.info) seq
  let read = fs_moves.reader s link
  assert read.info.file == a.info.file && fs.same read.info.revision a.info.revision
  let changed = fs_aliases.metadata s link fs.EDIT_INFO (fs_aliases.target b.info) (seq + 1)
  assert changed.file == installed.file
  assert (fs.open s link fs.WRITE read.info.revision).status == fs.Conflict
  assert (fs.open s link fs.READ read.info.revision).status == fs.Conflict
  let unqualified = fs.Token { read.info.revision.epoch, gen }
  assert (fs.open s first fs.WRITE unqualified).status == fs.Conflict
  assert (fs.open s next fs.WRITE unqualified).status == fs.Conflict
  let current = fs_client.opened s link fs.WRITE b.info.revision
  assert (fs.close s current fs.DISCARD (fs_client.noid ())).status == fs.Ok
  fs_client.body s next bytes
  print "fs: selected " a.info.file " " a.info.revision.epoch[0] " " a.info.revision.epoch[1] " " a.info.revision.serial " and " b.info.file " " b.info.revision.epoch[0] " " b.info.revision.epoch[1] " " b.info.revision.serial "\n"
  fs_namespace.release s a.file
  fs_namespace.release s b.file
  fs_namespace.release s read.file
}

fn main = {
  use std.fs
  let attach, _ = endpoint fs.Attach
  var service = fs.Root { attach }
  var s = fs_client.connected (ref service)
  let receipt = fs.recover s (fs_client.id 4)
  var mode = fs.EDIT_INFO
  var seq = u64 20
  if receipt.status == fs.Missing then {
    fs_client.save (ref s) "parent/leaf" "leaf" 1
    fs_client.save (ref s) "source/a" "a" 2
    fs_client.save (ref s) "source/b" "b" 3
    let source = fs_moves.reader (ref s) "source"
    let root = fs.lookup s 1
    let copied = fs.copyat s source root "copy" 0 (fs_client.id 4)
    assert copied.status == fs.Ok
    fs_namespace.release (ref s) root.file
    fs_namespace.release (ref s) source.file
    mode = fs.WRITE + fs.EXCLUSIVE
    seq = 10
  } else assert receipt.status == fs.Ok
  let leaf = fs_atomic.saved (ref s) 1
  let copiedroot = fs_atomic.saved (ref s) 4
  let r = fs_moves.reader (ref s) "copy"
  assert r.info.file == copiedroot.file && fs.same r.info.revision copiedroot.revision
  fs_namespace.release (ref s) r.file
  fs_moves.check (ref s) "parent/leaf" leaf "leaf"
  exercise (ref s) "path-alias" "parent" "parent/leaf" "leaf" 1 seq mode
  exercise (ref s) "copy-alias" "copy/a" "copy/b" "b" 4 (seq + 2) mode
}

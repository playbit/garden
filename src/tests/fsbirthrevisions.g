-- These birth records use the same mount and generation for multiple File IDs.
-- Save against the token from the actual alias read, then retarget it between
-- that read and the conditional open. Repeat the cases after archive replay.
fn exercise s ref std.fs.Session, link str, first str, next str, bytes str, gen u64, seq u64, mode int = {
  use std.fs
  let a = fsmoves.reader s first
  let b = fsmoves.reader s next
  assert a.info.file != b.info.file && !fs.same a.info.revision b.info.revision
  let installed = fsaliases.metadata s link mode (fsaliases.target a.info) seq
  let read = fsmoves.reader s link
  assert read.info.file == a.info.file && fs.same read.info.revision a.info.revision
  let changed = fsaliases.metadata s link fs.EDIT_INFO (fsaliases.target b.info) (seq + 1)
  assert changed.file == installed.file
  assert (fs.open s link fs.WRITE read.info.revision).status == fs.Conflict
  assert (fs.open s link fs.READ read.info.revision).status == fs.Conflict
  let unqualified = fs.Token { read.info.revision.epoch, gen }
  assert (fs.open s first fs.WRITE unqualified).status == fs.Conflict
  assert (fs.open s next fs.WRITE unqualified).status == fs.Conflict
  let current = fsclient.opened s link fs.WRITE b.info.revision
  assert (fs.close s current fs.DISCARD (fsclient.noid ())).status == fs.Ok
  fsclient.body s next bytes
  print "fs: selected " a.info.file " " a.info.revision.epoch[0] " " a.info.revision.epoch[1] " " a.info.revision.serial " and " b.info.file " " b.info.revision.epoch[0] " " b.info.revision.epoch[1] " " b.info.revision.serial "\n"
  fsnamespace.release s a.file
  fsnamespace.release s b.file
  fsnamespace.release s read.file
}

fn main = {
  use std.fs
  let attach, unused = endpoint fs.Attach
  var service = fs.Root { attach }
  var s = fsclient.connected (ref service)
  let receipt = fs.recover s (fsclient.id 4)
  var mode = fs.EDIT_INFO
  var seq = u64 20
  if receipt.status == fs.Missing then {
    let leaf = fsclient.save (ref s) "parent/leaf" "leaf" 1
    let a = fsclient.save (ref s) "source/a" "a" 2
    let b = fsclient.save (ref s) "source/b" "b" 3
    let source = fsmoves.reader (ref s) "source"
    let root = fs.lookup s 1
    let copied = fs.copyat s source root "copy" 0 (fsclient.id 4)
    assert copied.status == fs.Ok
    fsnamespace.release (ref s) root.file
    fsnamespace.release (ref s) source.file
    mode = fs.WRITE + fs.EXCLUSIVE
    seq = 10
  } else assert receipt.status == fs.Ok
  let leaf = fsatomic.saved (ref s) 1
  let copiedroot = fsatomic.saved (ref s) 4
  let r = fsmoves.reader (ref s) "copy"
  assert r.info.file == copiedroot.file && fs.same r.info.revision copiedroot.revision
  fsnamespace.release (ref s) r.file
  fsmoves.check (ref s) "parent/leaf" leaf "leaf"
  exercise (ref s) "path-alias" "parent" "parent/leaf" "leaf" 1 seq mode
  exercise (ref s) "copy-alias" "copy/a" "copy/b" "b" 4 (seq + 2) mode
}

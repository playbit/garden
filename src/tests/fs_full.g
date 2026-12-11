-- Fill an actual disposable device with verified replacements. On refusal,
-- the name and receipt must still select the last complete body.
fn check s ref std.fs.Session, info std.fs.FileInfo = {
  use std.fs
  let r = fs.open s "full" fs.READ (fs.any ())
  assert r.status == fs.Ok && fs.same r.info.revision info.revision
  assert sys.fs.blobs.same r.info.blob info.blob
  var tail = arr 1 byte
  let status, n = fs.read s r.file (load int info.descriptor 8 - 1) tail
  assert status == fs.Ok && n == 1 && tail[0] == 33
}

-- A blob-sized close can run out of pages before a small edit does.
-- Consume the remaining publication capacity with recoverable same-name moves.
fn edits s ref std.fs.Session, last std.fs.FileInfo, fill bool = {
  use std.fs
  let root = fs.lookup s 1
  let file = fs.lookup s last.file
  assert root.status == fs.Ok && file.status == fs.Ok
  for n in 2000..3025 {
    let id = fs_client.id (u64 n)
    let r = if fill then fs.move s file root "full" 0 id else fs.recover s id
    if r.status != fs.Ok then {
      assert r.status == (if fill then fs.Full else fs.Missing)
      assert (fs.recover s id).status == fs.Missing
      print "fs: full archive receipts through request " (n - 1) "\n"
      break
    }
    assert fs_moves.samebody r.info last && fs.same r.info.revision last.revision
  }
  assert (fs.move s file root "away" 0 (fs_client.id 4000)).status == fs.Full
  assert (fs.delete s file.file (fs_client.id 4001)).status == fs.Full
  assert (fs.recover s (fs_client.id 4000)).status == fs.Missing
  assert (fs.recover s (fs_client.id 4001)).status == fs.Missing
  let iter = fs_moves.listing s root.file
  fs_moves.listed s iter "full" last
  fs_moves.end s iter
  let children = fs_moves.listing s file.file
  fs_moves.end s children
  fs_moves.missing s "away"
}

-- One nonzero byte in each 4 KiB disk page, with a short final page.
fn main = {
  use std.fs
  let endpointroot, _ = endpoint fs.Attach
  var root = fs.Root { endpointroot }
  var s = fs_client.connected (ref root)
  let before = fs.open (ref s) "full" fs.READ (fs.any ())
  if before.status == fs.Ok then {
    edits (ref s) before.info false
    check (ref s) before.info
    print "fs: complete full-disk generation reopened " before.info.revision.serial "\n"
    return
  }
  assert before.status == fs.Missing
  var last = fs_client.save (ref s) "full" "!" 1
  for i in 2..1024 {
    let f = fs_client.opened (ref s) "full" fs.WRITE last.revision
    for page in 0..128 { fs_client.put (ref s) f (page * 4096) "!" }
    let id = fs_client.id (u64 i)
    let r = fs.close (ref s) f fs.SYNC id
    if r.status == fs.Full then {
      edits (ref s) last true
      check (ref s) last
      assert (fs.recover (ref s) id).status == fs.Missing
      print "fs: capacity refusal preserved revision " last.revision.serial "\n"
      return
    }
    assert r.status == fs.Ok && r.info.file == last.file
    last = r.info
  }
  panic "expected disk exhaustion"
}

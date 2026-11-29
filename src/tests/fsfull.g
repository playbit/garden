-- Fill an actual disposable device with verified replacements. On refusal,
-- the name and receipt must still select the last complete body.
fn check s ref std.fs.Session, info std.fs.FileInfo = {
  let r = std.fs.open s "full" std.fs.READ (std.fs.any ())
  assert r.status == std.fs.Ok && std.fs.same r.info.revision info.revision
  assert sys.fs.blobs.same r.info.blob info.blob
  var tail = arr 1 byte
  let status, n = std.fs.read s r.file (load int info.descriptor 8 - 1) tail
  assert status == std.fs.Ok && n == 1 && tail[0] == 33
}

-- A blob-sized close can run out of pages before a small edit does.
-- Consume the remaining publication capacity with recoverable same-name moves.
fn edits s ref std.fs.Session, last std.fs.FileInfo, fill bool = {
  let root = std.fs.lookup s 1
  let file = std.fs.lookup s last.file
  assert root.status == std.fs.Ok && file.status == std.fs.Ok
  for n in 2000..3025 {
    let id = fsclient.id (u64 n)
    let r = if fill then std.fs.move s file root "full" 0 id else std.fs.recover s id
    if r.status != std.fs.Ok then {
      assert r.status == (if fill then std.fs.Full else std.fs.Missing)
      assert (std.fs.recover s id).status == std.fs.Missing
      print "fs: full archive receipts through request " (n - 1) "\n"
      break
    }
    assert fsmoves.samebody r.info last && std.fs.same r.info.revision last.revision
  }
  assert (std.fs.move s file root "away" 0 (fsclient.id 4000)).status == std.fs.Full
  assert (std.fs.delete s file.file (fsclient.id 4001)).status == std.fs.Full
  assert (std.fs.recover s (fsclient.id 4000)).status == std.fs.Missing
  assert (std.fs.recover s (fsclient.id 4001)).status == std.fs.Missing
  let iter = fsmoves.listing s root.file
  fsmoves.listed s iter "full" last
  fsmoves.end s iter
  let children = fsmoves.listing s file.file
  fsmoves.end s children
  fsmoves.missing s "away"
}

-- One nonzero byte in each 4 KiB disk page, with a short final page.
fn main = {
  let endpointroot, unused = endpoint std.fs.Attach
  var root = std.fs.Root { endpointroot }
  var s = fsclient.connected (ref root)
  let before = std.fs.open (ref s) "full" std.fs.READ (std.fs.any ())
  if before.status == std.fs.Ok then {
    edits (ref s) before.info false
    check (ref s) before.info
    print "fs: complete full-disk generation reopened " before.info.revision.serial "\n"
    return
  }
  assert before.status == std.fs.Missing
  var last = fsclient.save (ref s) "full" "!" 1
  for i in 2..1024 {
    let f = fsclient.opened (ref s) "full" std.fs.WRITE last.revision
    for page in 0..128 { fsclient.put (ref s) f (page * 4096) "!" }
    let id = fsclient.id (u64 i)
    let r = std.fs.close (ref s) f std.fs.SYNC id
    if r.status == std.fs.Full then {
      edits (ref s) last true
      check (ref s) last
      assert (std.fs.recover (ref s) id).status == std.fs.Missing
      print "fs: capacity refusal preserved revision " last.revision.serial "\n"
      return
    }
    assert r.status == std.fs.Ok && r.info.file == last.file
    last = r.info
  }
  panic "expected disk exhaustion"
}

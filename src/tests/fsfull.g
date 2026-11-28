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

-- One nonzero byte in each 4 KiB disk page, with a short final page.
fn main = {
  let endpointroot, unused = endpoint std.fs.Attach
  var root = std.fs.Root { endpointroot }
  var s = fsclient.connected (ref root)
  let before = std.fs.open (ref s) "full" std.fs.READ (std.fs.any ())
  if before.status == std.fs.Ok then {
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

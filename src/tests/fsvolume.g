-- Exercise the publication limit with live edits and plenty of disk space.
fn main = {
  use std.fs
  let tx, unused = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fsclient.connected (ref root)
  let n = sys.fs.GENERATIONS
  let last = fs.recover s (fsclient.id (u64 n))
  if last.status == fs.Missing then {
    for i in 1..n + 1 {
      let writer = fsclient.opened (ref s) "item" fs.WRITE (fs.any ())
      let info = fsclient.closeok (ref s) writer (if i == n then fs.SYNC else 0) (u64 i)
      assert info.revision.serial == u64 i
    }
    print "fs: full edit history committed\n"
  } else {
    assert last.status == fs.Ok && last.info.revision.serial == u64 n
    let item = fsmoves.reader (ref s) "item"
    assert fs.same item.info.revision last.info.revision
    let first = fsatomic.saved (ref s) 1
    assert first.revision.serial == 1 && first.file == item.info.file
    let ok, selected = fs.head s item.file 0
    assert ok == fs.Ok && fs.same selected.assignment last.info.revision
    let end, extra = fs.head s item.file 1
    assert end == fs.End
    let writer = fsclient.opened (ref s) "item" fs.WRITE (fs.any ())
    assert (fs.close s writer fs.SYNC (fsclient.id (u64 n + 1))).status == fs.Full
    print "fs: full edit history reopened\n"
  }
}

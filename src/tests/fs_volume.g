-- Exercise the publication limit with live edits and plenty of disk space.
fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let n = sys.fs.GENERATIONS
  let last = fs.recover s (fs_client.id (u64 n))
  if last.status == fs.Missing then {
    for i in 1..n + 1 {
      let writer = fs_client.opened (ref s) "item" fs.WRITE (fs.any ())
      let info = fs_client.closeok (ref s) writer (if i == n then fs.SYNC else 0) (u64 i)
      assert info.revision.serial == u64 i
    }
    print "fs: full edit history committed\n"
  } else {
    assert last.status == fs.Ok && last.info.revision.serial == u64 n
    let item = fs_moves.reader (ref s) "item"
    assert fs.same item.info.revision last.info.revision
    let first = fs_atomic.saved (ref s) 1
    assert first.revision.serial == 1 && first.file == item.info.file
    let ok, selected = fs.head s item.file 0
    assert ok == fs.Ok && fs.same selected.assignment last.info.revision
    let end, _ = fs.head s item.file 1
    assert end == fs.End
    let writer = fs_client.opened (ref s) "item" fs.WRITE (fs.any ())
    assert (fs.close s writer fs.SYNC (fs_client.id (u64 n + 1))).status == fs.Full
    print "fs: full edit history reopened\n"
  }
}

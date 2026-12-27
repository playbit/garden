global source std.fs.Session
global destination std.fs.Session
global file std.fs.Result
global parent std.fs.Result

fn copying -> std.fs.Result = std.fs.copybetween (ref source) file (ref destination) parent "out" 0 (fs_client.id 4)

-- A canceled copy gives its reservation back. Its session lives on if the
-- answer to that is there at once, and otherwise ends. One that lives on is
-- used again, or its end would hide a reservation that was not given back.
fn main tx wchan std.fs.Attach = {
  use std.fs
  var service = fs.Root { tx }
  var observer = fs_client.connected (ref service)
  fs_client.save (ref observer) "source" "bytes" 1
  destination = fs_client.connected (ref service)
  parent = fs.lookup destination 1
  for _ in 0..17 {
    var reader = fs_client.connected (ref service)
    file = fs_moves.reader (ref reader) "source"
    let held = reader.rx
    let replies = try held
    let sendreply, delayed = channel fs.Reply 1
    reader.rx = Some delayed
    source = reader
    let taskcopy = spawn coro copying
    var pending = try recv replies
    assert pending.status == fs.Ok && pending.count > 0
    assert (fs.lookup destination 1).status == fs.Busy
    drop taskcopy
    if let _ = recv replies then panic "export session stayed open"
    assert !send sendreply pending
    let left = fs.lookup destination 1
    if left.status == fs.Offline then {
      destination = fs_client.connected (ref service)
      parent = fs.lookup destination 1
    } else fs_namespace.release (ref destination) left.file
  }
  let _ = fs_client.connected (ref service)
  assert (fs.recover observer (fs_client.id 4)).status == fs.Missing
  fs_moves.missing (ref observer) "out"
  print "fs: canceling 17 pending exports released destination reservations\n"
}

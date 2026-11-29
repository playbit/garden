global source std.fs.Session
global destination std.fs.Session
global file std.fs.Result
global parent std.fs.Result

fn copying -> std.fs.Result = std.fs.copybetween (ref source) file (ref destination) parent "out" 0 (fsclient.id 4)

fn main = {
  use std.fs
  let tx, unused = endpoint fs.Attach
  var service = fs.Root { tx }
  var observer = fsclient.connected (ref service)
  let saved = fsclient.save (ref observer) "source" "bytes" 1
  for i in 0..17 {
    var reader = fsclient.connected (ref service)
    destination = fsclient.connected (ref service)
    file = fsmoves.reader (ref reader) "source"
    parent = fs.lookup destination 1
    let held = reader.rx
    let replies = try held
    let sendreply, delayed = channel fs.Reply 1
    reader.rx = Some delayed
    source = reader
    let taskcopy = go copying
    var pending = try recv replies
    assert pending.status == fs.Ok && pending.count > 0
    assert (fs.lookup destination 1).status == fs.Busy
    drop taskcopy
    if let extra = recv replies then panic "export session stayed open"
    assert !send sendreply pending
    assert (fs.lookup destination 1).status == fs.Offline
  }
  let fresh = fsclient.connected (ref service)
  assert (fs.recover observer (fsclient.id 4)).status == fs.Missing
  fsmoves.missing (ref observer) "out"
  print "fs: canceling 17 pending exports released destination reservations\n"
}

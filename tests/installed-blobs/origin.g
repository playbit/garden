-- A disposable sys.fs with a local public object origin. Only this fixture's
-- binary carries the origin objects. Init, readers and their catalog stay stock.
fn main boot rchan sys.fs.Mount = {
  var m = try recv boot
  let mounted = sys.fs.mount (ref m)
  let port, requests = channel sys.fs.transfer.Open 1
  m.provider = Some port
  let worker = spawn coro origin requests
  sys.fs.sessions m mounted
  drop worker
}

fn origin requests rchan sys.fs.transfer.Open -> int = {
  use sys.fs.blobs sys.fs.transfer
  -- Each body message includes four bytes of status within SYS_MSG_MAX.
  var part = arr 4000 byte
  for request in requests {
    if request.upload then {
      retained (clone request.reply)
      continue
    }
    let size = recordread request.digest 0 part[0..0]
    print "installed origin " (sys.fs.shared.hex request.digest) " " size "\n"
    if size < 0 || size != request.size then {
      let _ = send request.reply transfer.Offer { status = blobs.Unavailable }
      continue
    }
    let tx, rx = channel arr byte 1
    var offer = transfer.Offer { body = Some rx }
    push offer.base 1
    if !send request.reply offer then continue
    var pos = 0
    while pos < size {
      let n = if size - pos < part.len - 4 then size - pos else part.len - 4
      assert recordread request.digest pos part[4..4 + n] == size
      if !send tx (transfer.chunk n part) then break
      pos = pos + n
    }
    if pos == size then { let _ = send tx (transfer.chunk 0 part) }
  }
  0
}

-- Give init a short-lived fs_client in probes where the reader already has a GUI role.
fn done = { }

-- A PUT for a catalog entry already kept at the fixture origin.
fn retained replytx wchan sys.fs.transfer.Offer = {
  use std.quic sys.fs.transfer
  let tx, requests = channel arr byte 1
  let replies, rx = channel arr byte 1
  assert send replytx transfer.Offer { tx = Some tx, rx = Some rx, epoch = 1 }
  let part = try recv requests
  assert part.len == 104 && std.ap.equal part[0..8] (encode quic.Header { op = quic.Write })
  let id = try decode std.fs.Digest part[8..40]
  var desc = arr 64 byte
  assert recordread id 0 desc == 64 && std.ap.equal desc part[40..104]
  assert send replies (encode quic.Header { op = quic.Write })
  let read = try recv requests
  assert std.ap.equal read (encode quic.Header { op = quic.WaitRead })
  var reply = arr 45 byte
  store reply 0 quic.Header { op = quic.WaitRead }
  store reply 8 (std.ap.header transfer.RETAINED 32)
  store reply 13 id
  assert send replies (copy reply[0..45])
}

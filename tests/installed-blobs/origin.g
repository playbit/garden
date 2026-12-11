-- A disposable sys.fs with a local public object origin. Only this fixture's
-- binary carries the origin objects. Init, readers and their catalog stay stock.
fn main = {
  let _, boot = endpoint sys.fs.Mount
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
  var part = arr 16388 byte
  for request in requests {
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

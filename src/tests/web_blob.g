-- Run as fs= with the web host's blobReadBase pointing at the test origin.
-- Enter through the ordinary source session to exercise verification and seal.
fn lookup s ref std.fs.Session, op int, bytes str -> std.fs.Reply = {
  use std.fs
  var req = fs.Request { op = op, count = (if op == fs.SHARE_MAP then bytes.len else 0) }
  store req.data 0 (sha256 (fs.blobinfo bytes.len 0 0 (sha256 bytes)))
  fs.call s req
}

fn rejected s ref std.fs.Session, body str = {
  use std.fs
  let fetch = lookup s fs.SHARE_FETCH body
  let mapped = lookup s fs.SHARE_MAP body
  assert fetch.status == fs.Damaged && mapped.status == fs.Missing
}

fn exercise tx wchan std.fs.Attach -> int = {
  use std.fs
  var root = fs.Root { tx }
  let status, opened = fs.connect root fs.Ordinary (arr 32 byte) 0
  assert status == fs.Ok
  var s = try opened
  var data = arr 4099 byte
  for i in 0..data.len { data[i] = byte (i % 251) }
  let empty = lookup s fs.SHARE_FETCH ""
  let large = lookup s fs.SHARE_FETCH data
  assert empty.status == fs.Ok && large.status == fs.Ok
  var saved = lookup s fs.SHARE_MAP data
  assert saved.status == fs.Ok
  if let memory = saved.memory then {
    let bytes = try map memory
    assert std.ap.equal bytes[0..data.len] data
  } else panic "missing mapped payload"
  rejected s "damaged"
  rejected s "short"
  rejected s "bad descriptor"
  print "web_blob: verified empty and multi-frame reads, rejected corrupt descriptor, short body and wrong digest before seal\n"
  0
}

fn main = {
  let _, boot = endpoint sys.fs.Mount
  var mount = try recv boot
  let tx, rx = channel std.fs.Attach 1
  mount.source = Some rx
  let _ = spawn coro exercise tx
  sys.fs.run mount std.fs.Ok
}

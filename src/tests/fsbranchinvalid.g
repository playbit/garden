-- Append a purported concurrent delete using the first branch's real
-- observed context. Vary one admission condition on each disposable disk.
fn overlong m ref sys.fs.Mount = {
  use sys.fs
  var c = fs.publication.Command { stamp = std.fs.Token { m.epoch, 17 }, file = 10316, parent = 1, flags = int fs.archive.BODY }
  var saved = fs.Saved { request = fsclient.id 99, grant = 1 }
  fs.filesystem = m.filesystem
  for j in 0..17 {
    var row = fs.copies.Row { parent = j - 1, info = std.fs.FileInfo { filesystem = m.filesystem, file = 10300 + j } }
    for i in 0..255 { push row.name 97 }
    if j == 16 then {
      row.info.descriptor = std.fs.blobinfo 0 1 1 (sha256 "")
      row.info.blob = sha256 row.info.descriptor
    }
    push fs.copies.rows row
  }
  for i in 0..16 { push fs.history fs.Saved { } }
  assert fs.groupwire.install c saved (buffer fs.resolver.Stamp) true == std.fs.Ok
  trim fs.history
}

fn main = {
  use sys.fs
  let admin, boot = endpoint fs.Mount
  var m = try recv boot
  if let archive = m.archive then { assert recordmount archive == 0 } else panic "missing archive"
  if m.first == 10204 then {
    overlong m
    fs.run m std.fs.Ok
    return
  }
  var bytes = arr 512 byte
  let source = fs.key 12
  var n = recordread source 0 bytes[0..0]
  assert n == 144 + 11 * 24 + 3 * 8 && recordread source 0 bytes[0..n] == n
  store bytes 8 (fsclient.id 99)
  store bytes 40 std.fs.Token { m.epoch, 17 }
  let variant = m.first - 10200
  if variant == 0 then {
    store bytes 136 (u32 2)
    n = n - 8
  } else if variant == 1 then {
    store bytes (n - 8) (int 10003)
  } else if variant == 2 then {
    store bytes 64 (int 10000)
  } else {
    assert variant == 3
    store bytes 144 std.fs.Token { m.epoch, 16 }
  }
  assert recordstage n == 0 && recordwrite 0 bytes[0..n] == 0 && recordfinish (fs.key 17) > 0
  fs.run m std.fs.Ok
}

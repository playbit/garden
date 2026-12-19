-- Offline preparation program. One length-prefixed
-- request at a time over the byte stream. The host packs the returned
-- words unchanged, so every curve address stays relative to its shape.
global request arr 8192 byte
global words arr std.outline.MAX_ROWS_BYTES byte

fn point data str, i int -> std.outline.Point = std.outline.Point { load f32 data i, load f32 data (i + 4) }

fn prepare data str -> std.outline.Prepared = {
  use std.outline
  var p = outline.Path { }
  var i = 0
  while i < data.len {
    let op = data[i]
    i = i + 1
    match op {
      0 => {
        assert outline.move p (point data i)
        i = i + 8
      }
      1 => {
        assert outline.line p (point data i)
        i = i + 8
      }
      2 => {
        assert outline.quad p (point data i) (point data (i + 8))
        i = i + 16
      }
      3 => assert outline.close p
      _ => panic "unexpected path command"
    }
  }
  try outline.prepare p words 0
}

fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte startup
  try send tx (copy "R")
  loop {
    var n = 0
    while n < 4 || n < 4 + int (load u32 request 0) {
      let chunk = try recv rx
      assert chunk.len > 0
      std.blit request[n..n + chunk.len] chunk
      n = n + chunk.len
    }
    assert n == 4 + int (load u32 request 0)
    if n == 4 then break
    let p = prepare request[4..n]
    var header = arr 20 byte
    store header 0 (u32 p.end)
    store header 4 p.bounds
    try send tx (copy header[0..20])
    var pos = 0
    while pos < p.end * 4 {
      let end = if p.end * 4 - pos > 4000 then pos + 4000 else p.end * 4
      try send tx (copy words[pos..end])
      pos = end
    }
  }
}

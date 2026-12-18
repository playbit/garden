-- Each test unit contains length-prefixed files. Compare every token
-- with lang/lex.c, including synthetic semicolons and file boundaries.
fn check data str, tx wchan arr byte = {
  use sys.compiler.lex
  var u = lex.Unit { }
  var i = 0
  var why = ""
  while i < data.len {
    if data.len - i < 4 then {
      why = "short file header"
      break
    }
    let n = int (load u32 data i)
    i = i + 4
    if n > data.len - i then {
      why = "short file"
      break
    }
    why = lex.scan u data[i..i + n]
    if why.len != 0 then break
    i = i + n
  }
  var header = arr 4 byte
  store header 0 (u32 why.len)
  try send tx (copy header[0..4])
  if why.len > 0 then {
    try send tx (copy why)
    return
  }
  let size = 4 + u.tokens.len * 12
  let mem = try memcreate ((size + 4095) / 4096 * 4096)
  let out = try map mem
  store out 0 (u32 u.quotes)
  for j in 0..u.tokens.len {
    let t = u.tokens[j]
    let p = 4 + j * 12
    store out p t.offset
    store out (p + 4) t.length
    store out (p + 8) (u32 (byte t.kind))
  }
  sendbytes tx out[0..size]
}

fn main port cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte port
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let n = int (load u32 header 0)
    if n == 0 then break
    assert n <= 16 * 1024 * 1024
    let mem = try memcreate ((n + 4095) / 4096 * 4096)
    let bytes = try map mem
    direct_link.read stream bytes[0..n]
    check bytes[0..n] (clone tx)
  }
  print "compiler: done\n"
}

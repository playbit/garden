fn check_unit data str, tx wchan arr byte = {
  use sys.compiler.parse sys.compiler
  var out = buffer byte
  var status = 2
  if data.len >= 6 && int (load u32 data 2) <= data.len - 6 then {
    let end = 6 + int (load u32 data 2)
    var s = compiler.snapshot.create compiler.snapshot.SPACES 0
    s.standalone = data[0] != 0
    var u = compiler.lex.Unit { }
    var p = parse.Parser { }
    var text = buffer byte
    status = compiler.unit.parse_files s data[end..data.len] u p text out
    if status == 0 then {
      var input = parse.Input { text[0..text.len], u.tokens[0..u.tokens.len] }
      status = compiler.unit.check_unit s p input data[6..end] (data[1] != 0) None out
    }
  }
  var result = buffer byte
  push result (byte status)
  parse.put result out[0..out.len]
  let ok = arr 4 byte
  try send tx (copy ok[0..4])
  sendbytes tx result[0..result.len]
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
    assert n <= 40 * 1024 * 1024
    let mem = try memcreate ((n + 4095) / 4096 * 4096)
    {
      let dst = try map mem
      direct_link.read stream dst[0..n]
    }
    let frozen = clone mem
    drop mem
    let bytes = map slice byte frozen
    check_unit bytes[0..n] (clone tx)
  }
  print "compiler: done\n"
}

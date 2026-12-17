-- The parent owns the disposable test port. Each compiler cell gets just
-- a read-only clone of one request and a separate reply channel.
fn compile request cap Memory, n int, reply wchan arr byte = {
  use sys.compiler
  let bytes = map slice byte request
  let mode = int bytes[34]
  let data = bytes[35..n]
  let why = compiler.input.check data
  if why.len != 0 then {
    try send reply (copy why)
    return
  }
  let target = compiler.input.Target { int (load u32 bytes 0), int (load u32 bytes 4), int (load u32 bytes 8), int (load u32 bytes 12), bytes[16..34] }
  if target.header != target.tag.len + 4 + 3 * 15 || target.page <= 0 || target.base % 4 != 0 || target.isa == 0 then {
    try send reply (copy "bad target")
    return
  }
  if mode == 1 then {
    ssa.check data
    arm64.run target
  }
  var page = compiler.arm64.Page { }
  if mode == 4 && !compiler.arm64.begin page target then {
    try send reply (copy "bad ARM64 target")
    return
  }
  var f = compiler.ssa.Func { }
  for entry in 1..4 {
    let err = compiler.ssa.build f data entry
    if err.len != 0 then {
      print "compiler entry " entry " failed: " err "\n"
      try send reply (copy err)
      return
    }
    if mode == 1 || mode == 2 then {
      print "entry " entry " peaks blocks " f.nb " values " f.peak " control depth " f.depth " operands " f.operands "\n"
      corpus.run f (mode == 2)
    }
    if mode == 3 && entry == 2 then corpus.fault f
    if mode == 4 && !compiler.arm64.emit page f then {
      print "encoder entry " entry " error " page.error "\n"
      try send reply (copy "ARM64 emission failed")
      return
    }
  }
  if mode == 4 then {
    try send reply (copy "")
    try send reply (copy page.bytes[0..page.size])
    return
  }
  let digest = sha256 data
  try send reply (copy "")
  try send reply (copy digest[0..32])
}

fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte startup
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let n = int (load u32 header 0)
    if n == 0 then break
    assert n >= 35 && n <= 35 + 8 + sys.compiler.input.MAX * 16
    let request = try memcreate ((n + 4095) / 4096 * 4096)
    {
      let bytes = try map request
      direct_link.read stream bytes[0..n]
    }
    let ro = clone request
    drop request
    let reply, result = channel arr byte
    let _ = try spawn cell compile ro n reply
    let why = try recv result
    store header 0 (u32 why.len)
    try send tx (copy header[0..4])
    if why.len > 0 then try send tx why else {
      let data = try recv result
      store header 0 (u32 data.len)
      try send tx (copy header[0..4])
      var pos = 0
      while pos < data.len {
        let end = if data.len - pos > 4000 then pos + 4000 else data.len
        try send tx (copy data[pos..end])
        pos = end
      }
    }
    for _ in result { panic "extra compiler reply" }
  }
  print "compiler: done\n"
}

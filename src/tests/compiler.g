-- The parent owns the disposable test port. Each compiler cell gets just
-- a read-only clone of one request and a separate reply channel.
fn compile request cap Memory, n int, reply wchan arr byte = {
  use sys.compiler
  let bytes = map slice byte request
  let mode = int bytes[34]
  let level = int bytes[35]
  let data = bytes[36..n]
  if level > 4 || mode > 8 || mode >= 7 && level != 0 then {
    try send reply (copy "bad compiler test")
    return
  }
  let target = compiler.input.Target { int (load u32 bytes 0), int (load u32 bytes 4), int (load u32 bytes 8), int (load u32 bytes 12), bytes[16..34] }
  if target.header != target.tag.len + 4 + 3 * 15 || target.page <= 0 || target.base % 4 != 0 || target.isa == 0 then {
    try send reply (copy "bad target")
    return
  }
  if mode >= 7 then {
    app.compile data (mode == 8) (clone reply)
    return
  }
  let why = compiler.input.check data
  if why.len != 0 then {
    try send reply (copy why)
    return
  }
  if mode == 1 && level == 0 then {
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
    let err = compiler.ssa.views f data entry (mode == 6 && entry == 2)
    if err.len != 0 then {
      print "compiler entry " entry " failed: " err "\n"
      try send reply (copy err)
      return
    }
    let failed = compiler.ssa.optimize f (if level > 3 then 3 else level)
    if failed.len != 0 then {
      print "optimizer entry " entry " failed: " failed "\n"
      try send reply (copy failed)
      return
    }
    if (mode == 5 || mode == 6) && entry == 2 then {
      var dst = arr 3 byte
      let outcome = compiler.ssa.eval f dst (if mode == 6 then "ab" else "abc") 0
      var result = arr 7 byte
      store result 0 (u32 outcome.trap)
      std.blit result[4..7] dst
      try send reply (copy "")
      try send reply (copy result[0..7])
      return
    }
    if mode == 1 || mode == 2 then {
      if mode == 1 && level == 3 then {
        for j in 1..f.nv + 1 {
          assert f.values[j].op != compiler.ssa.INBOUNDS && f.values[j].op != compiler.ssa.OVERFLOW
        }
      }
      print "entry " entry " peaks blocks " f.nb " values " f.peak " control depth " f.depth " operands " f.operands "\n"
      corpus.run f (mode == 2)
    }
    if mode == 3 && entry == 2 then corpus.fault f
    if mode == 4 && !compiler.arm64.emit page f (level == 4) then {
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
    assert n >= 36 && n <= 36 + 8 + sys.compiler.input.MAX * 16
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

-- Both the internal channel and the peer port have bounded packets.
-- Announce a successful result only once all bytes have been generated.
fn publish reply wchan arr byte, bytes str = {
  try send reply (copy "")
  sendbytes reply bytes
}

fn sendbytes reply wchan arr byte, bytes str = {
  var size = arr 4 byte
  store size 0 (u32 bytes.len)
  try send reply (copy size[0..4])
  var pos = 0
  while pos < bytes.len {
    let end = if bytes.len - pos > 4000 then pos + 4000 else bytes.len
    try send reply (copy bytes[pos..end])
    pos = end
  }
}

-- Each private record starts with u64 fields followed by u32 fields.
-- Check every offset and scalar before selecting its entry point.
fn record_symbol sig ref sys.compiler.input.Signature, t ref sys.compiler.layout.Table -> str = {
  use sys.compiler.input sys.compiler.layout
  if sig.stacks != 0 || sig.n < 1 || sig.n > 5 || sig.result != input.UNIT then return ""
  for i in 1..sig.n { if sig.params[i] != input.U32 then return "" }
  let arg = t.types[sig.params[0]]
  if arg.kind != layout.REF then return ""
  let record = t.types[t.fields[arg.first].ty]
  let wide = if sig.n == 2 && record.size == 80 then 4 else 2
  var narrow = 12
  if sig.n == 2 && record.size == 32 then narrow = 4
  if sig.n == 1 then {
    if record.size == 80 then narrow = 16
    if record.size == 72 then narrow = 14
  }
  if record.kind != layout.RECORD || record.size != wide * 8 + narrow * 4 || record.count != wide + narrow then return ""
  for i in 0..record.count {
    let field = t.fields[record.first + i]
    if field.ty != (if i < wide then input.U64 else input.U32) || field.offset != (if i < wide then i * 8 else (wide + i) * 4) then return ""
  }
  if sig.n == 1 then {
    if narrow == 16 then return "g_mailbox_reach"
    if narrow == 14 then return "g_endpoint_teardown"
    return "g_mailbox_handoff"
  }
  if narrow == 4 then return "g_cap_stream"
  if sig.n == 2 then return if wide == 4 then "g_object_release" else "g_mailbox_unbind"
  if sig.n == 3 then return "g_clone_install"
  if sig.n == 4 then return "g_cap_drop"
  "g_mailbox_discard"
}

-- Each trial has a distinct calling convention.
fn leaf_symbol sig ref sys.compiler.input.Signature -> str = {
  use sys.compiler.input
  if sig.stacks != 0 then return ""
  if (sig.n == 6 || sig.n == 7) && sig.result == input.INT then {
    for i in 0..sig.n { if sig.params[i] != input.U32 then return "" }
    return if sig.n == 6 then "g_mailbox_close" else "g_mailbox_finish"
  }
  if sig.n == 3 && sig.params[0] == input.U32 && sig.params[1] == input.U64 && sig.params[2] == input.U64 && sig.result == input.INT then return "g_clone_rights"
  if sig.n == 2 && sig.params[0] == input.U64 && sig.params[1] == input.U64 && sig.result == input.U64 then return "g_lookup_index"
  if sig.n == 4 && sig.params[0] == input.U32 && sig.params[1] == input.U32 && sig.params[2] == input.INT && sig.params[3] == input.INT && sig.result == input.INT then return "g_clone_reserve"
  if sig.n == 4 && sig.params[0] == input.U32 && sig.params[1] == input.U64 && sig.params[2] == input.U64 && sig.params[3] == input.U64 && sig.result == input.INT then return "g_clone_admit"
  if sig.n == 5 && sig.params[0] == input.U64 && sig.params[1] == input.U64 && sig.params[2] == input.U32 && sig.params[3] == input.U32 && sig.params[4] == input.U32 && sig.result == input.INT then return "g_lookup_match"
  ""
}

-- The checker takes a program. Emit only its one ordinary function,
-- with no startup, trap handler, support symbols or runtime bindings.
-- The function name is only used in trap reports.
-- Keep all verified arithmetic guards. For record functions
-- their failure exits return without the final completion store.
-- The only writes are to a disposable record. Scalar leaves still
-- reject every trap and no leaf links a trap handler.
fn leaf data str, obj ref sys.compiler.arm64.object.File, pool ref sys.compiler.ssa.Pool -> str = {
  use sys.compiler.ssa sys.compiler.arm64.object sys.compiler.input
  var p = input.Program { }
  let why = input.discover data p
  if why.len != 0 then return why
  if p.count != 2 || p.ng != 0 || p.assets != 0 || p.tasks then return "expected one stateless leaf"
  let name = record_symbol p.functions[2] p.table
  let record = name.len != 0
  let symbol = if record then name else leaf_symbol p.functions[2]
  if symbol.len == 0 then return "wrong leaf signature"
  var f = ssa.Func { }
  let err = ssa.lower f data p pool 2 false
  if err.len != 0 then return err
  for i in 1..f.nb + 1 {
    if f.blocks[i].term != ssa.TRAP then continue
    let reason = f.reasons[i] % 256
    if !record || reason != 1 && reason != 4 && reason != 5 then return "leaf can trap"
    f.blocks[i].term = ssa.RETURN
  }
  if object.symbol obj symbol != 1 || !object.add obj f 1 then return "leaf encoding failed"
  if obj.nr != 0 || pool.n != f.length || obj.frame > 64 then return "leaf needs support or a larger stack"
  pool.n = 0
  ""
}

-- The parent owns the disposable test port. Each compiler cell gets just
-- a read-only clone of one request and a separate reply channel.
fn compile request cap Memory, n int, reply wchan arr byte = {
  use sys.compiler
  let bytes = map slice byte request
  let mode = int bytes[34]
  let level = int bytes[35]
  let data = bytes[36..n]
  if level > 4 || mode > 14 || mode >= 7 && level != 0 then {
    try send reply (copy "bad compiler test")
    return
  }
  let target = compiler.guest.descriptor bytes
  if target.header != target.tag.len + 4 + 3 * 15 || target.page <= 0 || target.base % 4 != 0 || target.isa == 0 then {
    try send reply (copy "bad target")
    return
  }
  if mode >= 10 && mode <= 13 then {
    linker.compile data target mode (clone reply)
    return
  }
  if mode == 9 || mode == 14 then {
    var obj = compiler.arm64.object.create true
    var pool = compiler.ssa.Pool { }
    let error = if mode == 14 then leaf data obj pool else compiler.program.encode obj pool data
    if error.len > 0 then try send reply (copy error) else if !compiler.arm64.object.finish obj pool.bytes[0..pool.n] then try send reply (copy "invalid object") else {
      publish (clone reply) obj.bytes[0..obj.size]
    }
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
  var backing = arr compiler.arm64.LIMIT byte
  var page = compiler.arm64.Buffer { bytes = backing[0..backing.len] }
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
      publish (clone reply) result[0..7]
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
    if !compiler.linker.runtime target page.bytes[0..page.size] then {
      try send reply (copy "invalid standalone runtime")
      return
    }
    publish (clone reply) page.bytes[0..page.size]
    return
  }
  let digest = sha256 data
  publish (clone reply) digest[0..32]
}

-- A linker test can also carry an ELF object padded to exercise
-- the last byte of a program. Checked input retains its own limit.
fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte startup
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let n = int (load u32 header 0)
    if n == 0 then break
    assert n >= 36 && n <= 44 + sys.compiler.input.MAX * 16 + sys.compiler.linker.PROGRAM_MAX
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
      let size = try recv result
      assert size.len == 4
      var left = int (load u32 size 0)
      try send tx size
      while left > 0 {
        let chunk = try recv result
        assert chunk.len > 0 && chunk.len <= left
        left = left - chunk.len
        try send tx chunk
      }
    }
    for _ in result { panic "extra compiler reply" }
  }
  print "compiler: done\n"
}

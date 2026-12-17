-- Lengths of the checked stream, selected runtime, ordered assets
-- and program interface. The remaining bytes are the object list.
fn compile b str, target sys.compiler.input.Target, abi bool, reply wchan arr byte = {
  use sys.compiler.linker
  if b.len < 21 then {
    try send reply (copy "short linker request")
    return
  }
  let limit = int (load u32 b 0)
  let a = 21 + int (load u32 b 4)
  let c = a + int (load u32 b 8)
  let d = c + int (load u32 b 12)
  let e = d + int (load u32 b 16)
  if e > b.len || limit > linker.BLOCK || b[20] > 1 then {
    try send reply (copy "bad linker request")
    return
  }
  var obj = sys.compiler.arm64.object.File { }
  var pool = sys.compiler.ssa.Pool { }
  let err = if abi then app.encode b[21..a] obj pool else sys.compiler.program.encode obj pool b[21..a]
  if err.len > 0 then {
    try send reply (copy err)
    return
  }
  var l = linker.Link { }
  let mem = try memcreate linker.BLOCK
  let dst = try map mem
  let why = linker.flat l dst[0..limit] b[e..b.len] obj pool.bytes[0..pool.n] target b[a..c] (b[20] == 1) b[c..d] b[d..e]
  if why.len == 0 then {
    assert l.size > 0
    publish (clone reply) dst[0..l.size]
  } else {
    assert l.size == 0
    try send reply (copy why)
  }
}

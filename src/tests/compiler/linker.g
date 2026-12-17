-- Lengths of the checked stream, selected runtime, namespaces, assets
-- and program interface. The remaining bytes are the object list.
fn compile b str, target sys.compiler.input.Target, abi bool, reply wchan arr byte = {
  use sys.compiler.linker
  if b.len < 25 then {
    try send reply (copy "short linker request")
    return
  }
  let limit = int (load u32 b 0)
  let a = 25 + int (load u32 b 4)
  let c = a + int (load u32 b 8)
  let d = c + int (load u32 b 12)
  let e = d + int (load u32 b 16)
  let f = e + int (load u32 b 20)
  if f > b.len || limit > linker.BLOCK || b[24] > 1 then {
    try send reply (copy "bad linker request")
    return
  }
  var obj = sys.compiler.arm64.object.File { }
  var pool = sys.compiler.ssa.Pool { }
  let err = if abi then app.encode b[25..a] obj pool else sys.compiler.program.encode obj pool b[25..a]
  if err.len > 0 then {
    try send reply (copy err)
    return
  }
  var l = linker.Link { }
  let mem = try memcreate linker.BLOCK
  let dst = try map mem
  let meta = linker.Metadata { b[24] == 1, b[c..d], b[d..e], b[e..f] }
  let why = linker.flat l dst[0..limit] b[f..b.len] obj pool.bytes[0..pool.n] target b[a..c] meta
  if why.len == 0 then {
    assert l.size > 0
    publish (clone reply) dst[0..l.size]
  } else {
    assert l.size == 0
    try send reply (copy why)
  }
}

-- Exceed one runtime page in a single function and one MiB across
-- the object. Put the ABI test's live literal pool after all the
-- private calls so a short PC-relative address cannot reach it.
fn stress obj ref sys.compiler.arm64.object.File = {
  use sys.compiler.ssa sys.compiler sys.compiler.arm64.object
  var f = ssa.Func { nb = 1, nv = 1 }
  f.blocks[1] = ssa.Block { term = ssa.RETURN, first = 1, end = 2, mem = 1, site = 1 }
  push f.values ssa.Value { }
  push f.values ssa.Value { op = ssa.INIT, ty = ssa.MEM, block = 1, site = 1 }
  let first = compiler.program.symbol obj (obj.count + 1)
  assert (ssa.verify f).len == 0 && object.add obj f first
  push f.values ssa.Value { op = ssa.CONST, ty = ssa.INT, block = 1, site = 1, imm = 23 }
  for i in 0..16 { f.args[i] = 2 }
  for i in 0..7000 {
    let id = compiler.program.symbol obj (obj.count + 1)
    let count = if i == 0 then 96 else 14
    f.na = if i == 0 then 16 else 4
    f.nv = 2 + count
    while f.values.len <= f.nv { push f.values ssa.Value { } }
    f.blocks[1].end = f.nv + 1
    f.blocks[1].mem = f.nv
    for j in 3..f.nv + 1 {
      let prev = if j == 3 then 1 else j - 1
      f.values[j] = ssa.Value { op = ssa.CALL, ty = ssa.MEM, b = f.na, c = id - 1, d = prev, block = 1, site = 1 }
    }
    if i < 2 then assert (ssa.verify f).len == 0
    assert object.add obj f id
    if i == 0 then assert obj.symbols[id].size > 4096
  }
  assert obj.text > 0x200000 && obj.nr > 98000
}

-- Lengths of the checked stream, selected runtime, namespaces, assets
-- and program interface. The remaining bytes are the object list.
fn build b str, target sys.compiler.input.Target, mode int, dst view byte, obj ref sys.compiler.arm64.object.File -> int, str = {
  use sys.compiler.linker
  if b.len < 25 then return 0, "short linker request"
  let limit = int (load u32 b 0)
  let a = 25 + int (load u32 b 4)
  let c = a + int (load u32 b 8)
  let d = c + int (load u32 b 12)
  let e = d + int (load u32 b 16)
  let f = e + int (load u32 b 20)
  if f > b.len || limit > linker.PROGRAM_MAX || b[24] > 1 then { return 0, "bad linker request" }
  var pool = sys.compiler.ssa.Pool { }
  let err = if mode != 11 then app.encode b[25..a] obj pool else sys.compiler.program.encode obj pool b[25..a]
  if err.len > 0 then return 0, err
  if mode >= 12 then stress obj
  if mode == 13 then {
    assert sys.compiler.arm64.object.finish obj pool.bytes[0..pool.n]
    return obj.size, ""
  }
  var l = linker.Link { }
  let meta = linker.Metadata { b[24] == 1, b[c..d], b[d..e], b[e..f] }
  let why = linker.flat l dst[0..limit] b[f..b.len] obj pool.bytes[0..pool.n] target b[a..c] meta
  assert why.len == 0 == (l.size > 0)
  return l.size, why
}

fn compile b str, target sys.compiler.input.Target, mode int, reply wchan arr byte = {
  var obj = sys.compiler.arm64.object.create (mode == 13)
  let mem = try memcreate sys.compiler.linker.PROGRAM_MAX
  let dst = try map mem
  let n, why = build b target mode dst obj
  if why.len > 0 then try send reply (copy why) else if mode == 13 then {
    publish reply obj.bytes[0..n]
  } else publish reply dst[0..n]
}

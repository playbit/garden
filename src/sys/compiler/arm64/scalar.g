-- An overflow predicate follows its one producer in the same block.
-- Flags survive spill transfers and the predicate feeds the trap edge.
-- FCMP reports unordered as C=V=1, Z=N=0. EQ, NE, GT and GE
-- already have the required truth values. MI and LS exclude unordered.
fn predicate f ref ssa.Func, id int -> int = {
  let v = f.values[id]
  let a = f.values[v.a]
  if input.floating a.ty then {
    if v.op == ssa.LT then return 4
    if v.op == ssa.LE then return 9
  }
  if v.op == ssa.OVERFLOW then {
    if a.op == ssa.CONVERT && input.floating f.values[a.a].ty then return 5
    if a.op == ssa.DIV || a.op == ssa.REM then return 0
    if a.op == ssa.CONVERT || a.op == ssa.MUL || input.width a.ty < 64 then return 1
    if input.unsigned a.ty then return if a.op == ssa.SUB then 3 else 2
  }
  if v.op >= ssa.LT && v.op <= ssa.GE && input.unsigned a.ty then {
    if v.op == ssa.LT then return 3
    if v.op == ssa.LE then return 9
    if v.op == ssa.GT then return 8
    return 2
  }
  condition v.op
}

-- Values of narrow types are kept sign- or zero-extended in registers.
-- Compare a narrowed result with the wide one. For conversions across
-- signedness the high bit of the source must also be zero.
fn convert p ref Buffer, ty int, source int, dst int, a int = {
  extend p ty 16 a
  word p (triple 0xca000000 17 16 a)
  if input.signed ty != input.signed source then word p (triple 0xaa40fc00 17 17 a)
  word p (immediate 0xf100001f 0 17 0)
  word p (move dst 16)
}

fn math p ref Buffer, v ssa.Value, dst int, a int, b int = {
  let narrow = input.width v.ty < 64
  let signed = input.signed v.ty
  if v.op == ssa.DIV || v.op == ssa.REM then {
    if signed then {
      let min = if narrow then -int (u64 1 << u64 (input.width v.ty - 1)) else -9223372036854775808
      constant p 16 min
      word p (0xb100041f | u32 b << 5)
      word p (0xfa500000 | u32 a << 5)
    }
    let q = if v.op == ssa.REM then 16 else dst
    word p (triple (if signed then 0x9ac00c00 else 0x9ac00800) q a b)
    if v.op == ssa.REM then word p (triple (0x9b008000 | u32 a << 10) dst q b)
    return
  }
  if narrow then {
    let ins = if v.op == ssa.MUL then u32 0x9b007c00 else if v.op == ssa.SUB then u32 0xcb000000 else u32 0x8b000000
    word p (triple ins 16 a b)
    extend p v.ty dst 16
    word p (cmp dst 16)
  } else if v.op == ssa.MUL then {
    word p (triple (if signed then 0x9b407c00 else 0x9bc07c00) 16 a b)
    word p (triple 0x9b007c00 dst a b)
    if signed then word p (0xeb80fc1f | u32 dst << 16 | u32 16 << 5) else word p (immediate 0xf100001f 0 16 0)
  } else word p (triple 0xeb000000 dst a b)
}

fn bitwise p ref Buffer, v ssa.Value, dst int, a int, b int = {
  let ins = match v.op {
    ssa.BITAND => u32 0x8a000000
    ssa.BITOR => u32 0xaa000000
    ssa.BITXOR => u32 0xca000000
    ssa.SHL => u32 0x9ac02000
    ssa.SHR => u32 0x9ac02400
    _ => u32 0
  }
  if v.op == ssa.NOT then {
    if v.ty == ssa.BOOL then word p (0xd2400000 | u32 a << 5 | u32 dst) else word p (0xaa2003e0 | u32 a << 16 | u32 dst)
  } else word p (triple ins dst a b)
  if v.op == ssa.SHL || v.op == ssa.NOT && v.ty != ssa.BOOL then extend p v.ty dst dst
}

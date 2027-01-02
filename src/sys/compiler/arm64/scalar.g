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

-- Values of narrow types are kept sign- or zero-extended in registers, so
-- a value that fits is the same word in both types. Otherwise a bit past
-- the target's is set, or the sign extension of its low part differs.
fn convert p ref Buffer, ty int, source int, dst int, a int, checked bool = {
  if checked then {
    let width = input.width ty
    let signed = input.signed ty
    if signed == input.signed source && (signed || width == 64) then {
      let option = if width == 8 then u32 0x8000 else if width == 16 then u32 0xa000 else if width == 32 then u32 0xc000 else u32 0xe000
      word p (0xeb20001f | option | u32 a << 16 | u32 a << 5)
    } else {
      let bits = width - (if signed || width == 64 then 1 else 0)
      word p (0xf200001f | run bits (64 - bits) | u32 a << 5)
    }
  }
  if dst != a then word p (move dst a)
}

-- imm is the second operand if it is not negative.
-- A power of two that divides a dividend which is not negative is a shift.
fn math p ref Buffer, v ssa.Value, dst int, a int, b int, imm int, checked bool = {
  let narrow = input.width v.ty < 64
  let signed = input.signed v.ty
  if v.op == ssa.DIV || v.op == ssa.REM then {
    if imm > 0 then {
      word p ((if v.op == ssa.DIV then 0xd340fc00 | u32 (power imm) << 16 else 0x92000000 | ones (imm - 1)) | u32 a << 5 | u32 dst)
      return
    }
    if checked then {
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
  if v.op == ssa.MUL && !(checked && !narrow) then {
    let r = if checked then 16 else dst
    word p (triple 0x9b007c00 r a b)
    if checked then shrink p v.ty dst
    return
  }
  if v.op == ssa.MUL then {
    word p (triple (if signed then 0x9b407c00 else 0x9bc07c00) 16 a b)
    word p (triple 0x9b007c00 dst a b)
    if signed then word p (0xeb80fc1f | u32 dst << 16 | u32 16 << 5) else word p (immediate 0xf100001f 0 16 0)
    return
  }
  let flags = if checked && !narrow then u32 0x20000000 else u32 0
  let op = (if v.op == ssa.SUB then u32 0xc0000000 else u32 0x80000000) | flags
  let r = if checked && narrow then 16 else dst
  if imm >= 0 then word p (immediate (op | 0x11000000) r a imm) else word p (triple (op | 0x0b000000) r a b)
  if checked && narrow then shrink p v.ty dst
}

-- Narrow the wide result in x16 and compare the two.
fn shrink p ref Buffer, ty int, dst int = {
  extend p ty dst 16
  word p (cmp dst 16)
}

fn bitwise p ref Buffer, v ssa.Value, dst int, a int, b int, imm int, fixed bool = {
  if v.op == ssa.NOT then {
    if v.ty == ssa.BOOL then word p (0xd2400000 | u32 a << 5 | u32 dst) else word p (0xaa2003e0 | u32 a << 16 | u32 dst)
  } else if fixed then {
    let op = match v.op {
      ssa.BITAND => 0x92000000 | ones imm
      ssa.BITOR => 0xb2000000 | ones imm
      ssa.BITXOR => 0xd2000000 | ones imm
      ssa.SHL => 0xd3400000 | u32 ((64 - imm) % 64) << 16 | u32 (63 - imm) << 10
      _ => 0xd340fc00 | u32 imm << 16
    }
    word p (op | u32 a << 5 | u32 dst)
  } else {
    let ins = match v.op {
      ssa.BITAND => u32 0x8a000000
      ssa.BITOR => u32 0xaa000000
      ssa.BITXOR => u32 0xca000000
      ssa.SHL => u32 0x9ac02000
      ssa.SHR => u32 0x9ac02400
      _ => u32 0
    }
    word p (triple ins dst a b)
  }
  if v.op == ssa.SHL || v.op == ssa.NOT && v.ty != ssa.BOOL then extend p v.ty dst dst
}

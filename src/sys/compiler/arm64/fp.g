-- Ordinary G calls carry the exact bits of each scalar in a general
-- register or spill slot. Only a single operation uses the caller-saved
-- vector scratch registers v0 to v2. The result rounds before any next
-- operation, so a multiply and add stay distinct even in the same block.
fn read p ref Buffer, ty int, v int, r int = {
  let ins = if ty == input.F32 then u32 0x1e270000 else u32 0x9e670000
  word p (ins | u32 r << 5 | u32 v)
}

fn write p ref Buffer, ty int, dst int = {
  let ins = if ty == input.F32 then u32 0x1e260000 else u32 0x9e660000
  word p (ins | u32 dst)
}

fn compare p ref Buffer, ty int, a int, b int = {
  read p ty 0 a
  read p ty 1 b
  word p (if ty == input.F32 then 0x1e212000 else 0x1e612000)
}

fn math p ref Buffer, v ssa.Value, dst int, a int, b int = {
  read p v.ty 0 a
  if v.op != ssa.FNEG then read p v.ty 1 b
  let ins = match v.op {
    ssa.ADD => u32 0x1e212800
    ssa.SUB => u32 0x1e213800
    ssa.MUL => u32 0x1e210800
    ssa.DIV => u32 0x1e211800
    ssa.FNEG => u32 0x1e214000
    _ => u32 0
  }
  if ins == 0 then {
    let _ = fail p BAD_FUNCTION
    return
  }
  word p (if v.ty == input.F64 then ins | 0x400000 else ins)
  write p v.ty dst
}

-- FRINTZ truncates before the range test, so e.g. -0.75 converts to
-- unsigned zero. Widen f32 exactly. Both limits are powers of two, or
-- zero. FCCMP makes MI true only for ordered values in [lower,upper).
-- FCVTZS and FCVTZU leave NZCV intact for the following trap edge.
fn truncate p ref Buffer, ty int, dst int = {
  word p 0x1e65c000
  let signed = input.signed ty
  let bits = input.width ty - (if signed then 1 else 0)
  word p (0xd2e00010 | u32 (1023 + bits) << 9)
  read p input.F64 1 16
  if signed then {
    word p 0x1e614022
    word p 0x1e622000
  } else word p 0x1e602008
  word p 0x1e61a400
  word p ((if signed then u32 0x9e780000 else u32 0x9e790000) | u32 dst)
}

fn convert p ref Buffer, ty int, source int, dst int, a int = {
  if input.floating source then {
    read p source 0 a
    if source == input.F32 && ty != input.F32 then word p 0x1e22c000
    if source == input.F64 && ty == input.F32 then word p 0x1e624000
    if input.integer ty then {
      truncate p ty dst
      return
    }
  } else {
    let ins = if input.signed source then u32 0x9e220000 else u32 0x9e230000
    word p ((if ty == input.F64 then ins | 0x400000 else ins) | u32 a << 5)
  }
  write p ty dst
}

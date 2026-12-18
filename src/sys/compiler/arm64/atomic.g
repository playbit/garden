-- Subtract the full transfer size from len. If len is smaller, CCMP
-- supplies C=1,Z=0 so LS fails. An unsigned compare also excludes off < 0.
fn fits p ref Buffer, size int, dst int, off int, len int = {
  constant p 16 size
  word p (triple 0xeb000000 16 len 16)
  word p (0xfa502002 | u32 off << 5)
  word p (cset dst 9)
}

fn scale width int -> u32 = if width == 8 then 0 else if width == 16 then 1 else if width == 32 then 2 else 3

-- Both target profiles include LSE. Match the sequentially consistent
-- operations in lang/cmsg.c. CAS overwrites its expected argument, so
-- keep a copy in x16, including when either argument is spilled.
fn access p ref Buffer, op int, ty int, dst int, ptr int, value int, next int = {
  let bits = scale (input.width ty) << 30 | u32 ptr << 5
  if op == ssa.ASTORE then {
    word p (0x089ffc00 | bits | u32 value)
    return
  }
  if op == ssa.ACAS then {
    word p (move 16 value)
    word p (0x08f0fc00 | bits | u32 next)
    if input.signed ty then extend p ty 16 16
    word p (cmp 16 value)
    word p (cset dst 0)
    return
  }
  if op == ssa.ALOAD then word p (0x08dffc00 | bits | u32 dst) else {
    let base = if op == ssa.AADD then u32 0x38e00000 else u32 0x38e08000
    word p (base | bits | u32 value << 16 | u32 dst)
  }
  if input.signed ty then extend p ty dst dst
}

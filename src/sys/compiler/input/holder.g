-- A pending destination cannot be consumed as an ordinary operand.
-- The push marker also records the buffer type until its length is
-- checked again and the element is published.
const BASE int = 2 * TYPE_RADIX * TYPE_RADIX

const CHILD int = BASE * 2
const PUSHING int = BASE * 3

fn compatible t ref layout.Table, dst int, src int -> bool = {
  if dst == src || src > 0 && t.types[dst].source == src then return true
  if t.types[dst].kind != layout.SIZED then return false
  let elem = layout.element t dst
  elem > 0 && elem == layout.element t src
}

-- A referenced record with a growable tail already owns its
-- data stack. Clear the fixed fields and reset the tail length.
fn check s ref Check, op Op, t ref layout.Table -> bool = {
  let id = op.id
  let ty = op.ty
  let base = op.imm
  if op.op == BEGIN_MAKE then {
    if !layout.dynamic t ty || t.types[ty].kind != layout.RECORD && t.types[ty].kind != layout.VARIANT then return false
    if id == 0 && base == 0 then {
      let item = t.types[ty]
      if s.height <= s.scopes[s.depth].height || item.shape != 2 && !(item.kind == layout.RECORD && item.shape == 4) then return false
      let ptr = s.stack[s.height - 1]
      if !layout.valid t ptr || !reference t ptr ty then return false
      s.height = s.height - 1
    } else if id == 0 then {
      if s.height <= s.scopes[s.depth].height then return false
      let marker = s.stack[s.height - 1]
      if marker < BASE then return false
      let parent = t.types[marker % TYPE_RADIX]
      if base < 1 || base > parent.count || t.fields[parent.first + base - 1].ty != ty then return false
    } else if base != 0 then return false
    s.stack[s.height] = (if id == 0 then CHILD else BASE) + ty
    s.height = s.height + 1
    return true
  }
  if op.op == END_MAKE then {
    if base != 0 || s.height <= s.scopes[s.depth].height then return false
    let marker = s.stack[s.height - 1]
    if marker == CHILD + ty then s.height = s.height - 1 else if marker == BASE + ty then s.stack[s.height - 1] = ty else return false
    return true
  }
  if !layout.valid t base then return false
  let item = t.types[base]
  if op.op == INIT_FIELD then {
    if ty == UNIT || id == 0 || id > item.count || !pop s ty || s.height <= s.scopes[s.depth].height then return false
    let marker = s.stack[s.height - 1]
    let dst = t.fields[item.first + id - 1].ty
    if dst != ty && t.types[dst].source != ty && !layout.wide t ty then return false
    return marker >= BASE && marker % TYPE_RADIX == base && compatible t dst ty
  }
  if item.kind != layout.GROW || !layout.held t base then return false
  let elem = t.fields[item.first].ty
  let marker = PUSHING + TYPE_RADIX * base + elem
  if op.op == BEGIN_PUSH then {
    if elem != ty || !pop s base then return false
    s.stack[s.height] = marker
    s.height = s.height + 1
    return true
  }
  if id > 1 || id == 1 && !pop s elem || !reference t ty elem then return false
  if s.height <= s.scopes[s.depth].height || s.stack[s.height - 1] != marker then return false
  s.stack[s.height - 1] = ty
  true
}

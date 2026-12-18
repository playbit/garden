-- Schema literals are compile-time constants, never caller supplied
-- operands. Only the immediately following codec may consume one.
const MARKER int = TYPE_RADIX * TYPE_RADIX

fn check s ref Check, table ref layout.Table, x Op -> bool = {
  if x.imm < 0 || x.imm >= (STACKS + 1) * TYPE_RADIX || !layout.valid table x.ty then return false
  if s.height <= s.scopes[s.depth].height || s.stack[s.height - 1] != MARKER then return false
  s.height = s.height - 1
  let ty = x.imm % TYPE_RADIX
  let dest = x.imm / TYPE_RADIX
  if !layout.valid table ty || !pop s (if x.id == ENCODE then ty else STR) then return false
  let item = table.types[ty]
  let result = table.types[x.ty]
  let held = item.kind == layout.RECORD && item.shape == 2
  if x.id == ENCODE then {
    if result.kind != layout.SIZED || layout.element table x.ty != BYTE then return false
    if dest == 0 then {
      if s.height <= s.scopes[s.depth].height then return false
      let marker = s.stack[s.height - 1]
      if marker < holder.BASE then return false
      let parent = table.types[marker % TYPE_RADIX]
      if parent.kind != layout.RECORD || parent.shape < 3 || parent.count == 0 then return false
      if table.fields[parent.first + parent.count - 1].ty != x.ty then return false
    }
    if !item.flat && !held && item.shape < 3 then return false
  } else {
    if !item.flat && !held || held != (dest > 0) then return false
    if result.kind != layout.RECORD || result.count != 2 then return false
    if table.fields[result.first].ty != BOOL || table.fields[result.first + 1].ty != ty then return false
  }
  s.stack[s.height] = x.ty
  s.height = s.height + 1
  true
}

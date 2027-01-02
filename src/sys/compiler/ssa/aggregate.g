-- An inline aggregate lives at a stable address. A binding owns its
-- bytes, a field or index can borrow them, and a call returning a record
-- takes its destination as the last argument. No callee frame escapes.
fn slot f ref Func, s ref Builder, size int -> int = {
  let offset = f.storage
  f.storage = offset + layout.round size 8
  emit f s { op = FRAME, ty = PTR, imm = offset }
}

fn literal f ref Func, s ref Builder, value int -> int = emit f s { op = CONST, ty = INT, imm = value }

fn address f ref Func, s ref Builder, base int, offset int -> int = {
  if offset == 0 then return base
  emit f s { op = OFFSET, ty = PTR, a = base, imm = offset }
}

fn read f ref Func, s ref Builder, base int, ty int -> int = emit f s { op = READ, ty = ty, a = base, c = s.path.slots[0] }

fn store_value f ref Func, s ref Builder, base int, value int = {
  s.path.slots[0] = emit f s { op = UPDATE, ty = MEM, a = base, b = value, d = s.path.slots[0] }
}

fn transfer f ref Func, s ref Builder, p ref input.Program, ty int, dst int, src int -> bool = {
  transfer_bytes f s dst src p.table.types[ty].size p.clear p.move
}

-- One byte in the frame names the data stack that each home owns. The
-- function starts with none and gives them all back when it returns.
fn places f ref Func, s ref Builder, count int = {
  s.homes = count
  s.places = slot f s count
  for i in 0..(count + 7) / 8 { store_value f s (address f s s.places (i * 8)) (literal f s 0) }
}

-- The runtime takes a global's number, or the address of a local place.
-- What asks for one can give it a stack.
fn home f ref Func, s ref Builder, k int -> int = {
  if k < s.globals then return literal f s k
  let id = k - s.globals
  if id < 0 || id >= s.homes then {
    s.failed = 4
    return 0
  }
  s.filled = s.filled | u64 1 << u64 id
  address f s s.places id
}

-- The values in these filled places are dead. Their stacks go back in one
-- call.
fn idle f ref Func, s ref Builder, symbol int, dead u64 -> bool = {
  s.filled = s.filled ^ dead
  if dead == 0 || s.path.current == 0 then return true
  var first = 0
  while dead >> u64 first & 1 == 0 { first = first + 1 }
  put s (address f s s.places first)
  put s (literal f s (source.literal_bits (dead >> u64 first) false))
  invoke f s symbol 2 input.UNIT
}

-- A call that can take a data stack. All of them can hold a value, so the
-- runtime also gets this function's name and statement for its report.
fn claim f ref Func, s ref Builder, symbol int, count int, ty int -> bool = {
  if !invoke f s symbol count ty || s.failed != 0 then return false
  let last = s.path.slots[0]
  f.values[if f.values[last].op == CALL then last else f.values[last].a].imm = 1
  true
}

-- The result keeps the stacks that it points into. A tuple's words can
-- each be such an address.
fn leave f ref Func, s ref Builder, symbol int, result int, words int -> bool = {
  if s.homes == 0 then return true
  put s (address f s s.places 0)
  put s (literal f s s.homes)
  put s (if result == 0 then literal f s 0 else result)
  put s (literal f s words)
  invoke f s symbol 4 input.UNIT
}

-- A failed put leaves the live operands below the arguments.
-- Do not consume them as arguments to the memory operation.
fn transfer_bytes f ref Func, s ref Builder, dst int, src int, size int, clear int, move int -> bool = {
  put s dst
  put s (if src == 0 then literal f s 0 else src)
  put s (literal f s size)
  s.failed == 0 && invoke f s (if src == 0 then clear else move) 3 input.UNIT
}

fn fetch f ref Func, s ref Builder, t ref layout.Table, base int, ty int = {
  if layout.aggregate t ty || layout.dynamic t ty then put s base else if layout.wide t ty then {
    let ptr = read f s base PTR
    putwide s ptr (read f s (address f s base 8) INT)
  } else put s (read f s base (if ty >= layout.FIRST then PTR else ty))
}

fn assign f ref Func, s ref Builder, p ref input.Program, dst int, ty int, first int, second int -> bool = {
  if layout.aggregate p.table ty then return transfer f s p ty dst first
  store_value f s dst first
  if layout.wide p.table ty then store_value f s (address f s dst 8) second
  true
}

fn construct f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let item = p.table.types[op.ty]
  let dst = slot f s item.size
  if !transfer f s p op.ty dst 0 then return false
  let first = s.count - op.id
  if first < 0 then return false
  for i in first..s.count {
    let field = p.table.fields[item.first + s.ordinals[i] - 1]
    let addr = address f s dst field.offset
    if !assign f s p addr field.ty s.stack[i] s.extra[i] then return false
  }
  s.count = first
  put s dst
  true
}

-- Relative links store zero for None, otherwise an i32 displacement
-- from the field itself. Check both failure cases before the write.
fn link f ref Func, s ref Builder, dst int, op input.Op -> bool = {
  if op.op == input.LINK_LOAD then {
    let delta = read f s dst input.I32
    put s (emit f s { op = RESOLVE, ty = PTR, a = dst, b = delta })
    return true
  }
  let target = take s
  guard f s (emit f s { op = NE, ty = BOOL, a = target, b = dst }) true 11
  let delta = emit f s { op = DISTANCE, ty = INT, a = dst, b = target }
  let narrow = emit f s { op = CONVERT, ty = input.I32, a = delta }
  overflow f s narrow 12
  store_value f s dst narrow
  true
}

fn field f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let member = p.table.fields[p.table.types[op.imm].first + op.id - 1]
  if s.count == 0 then return false
  let original = s.origin[s.count - 1]
  let dst = address f s (take s) member.offset
  if op.op == input.LINK_LOAD || op.op == input.LINK_STORE then return link f s dst op
  if op.op == input.SET_FIELD then {
    if op.ty != input.UNIT then return holder.copy_slice f s p dst member.ty
    let value = take s
    if layout.dynamic p.table op.imm then return holder.store_part f s p dst member.ty value s.extra[s.count]
    return assign f s p dst member.ty value s.extra[s.count]
  }
  if p.table.types[op.imm].pack != 0 && layout.dynamic p.table member.ty then put s (read f s dst PTR) else if op.op == input.FIELD_ADDR then put s dst else if layout.held p.table op.imm then return holder.load_part f s p dst member.ty else fetch f s p.table dst member.ty
  if original != 0 && layout.aggregate p.table member.ty then s.origin[s.count - 1] = original
  true
}

fn subrange f ref Func, s ref Builder, base int, n int, stride int = {
  let hi = take s
  let lo = take s
  let zero = literal f s 0
  guard f s (emit f s { op = GE, ty = BOOL, a = lo, b = zero }) true 7
  guard f s (emit f s { op = LE, ty = BOOL, a = lo, b = hi }) true 7
  guard f s (emit f s { op = LE, ty = BOOL, a = hi, b = n }) true 7
  let start = emit f s { op = SPAN, ty = PTR, a = base, b = lo, imm = stride }
  let size = emit f s { op = SUB, ty = INT, a = hi, b = lo }
  overflow f s size 1
  putwide s start size
}

fn element f ref Func, s ref Builder, base int, n int, stride int -> int = {
  let idx = take s
  guard f s (emit f s { op = INBOUNDS, ty = BOOL, a = idx, b = n }) true 6
  emit f s { op = ELEMENT, ty = PTR, a = base, b = idx, imm = stride }
}

-- Project a counted sequence at the point of use. A trim or
-- push may have changed the count since its last projection.
fn counted f ref Func, s ref Builder, header int -> int, int = {
  let length = read f s header INT
  address f s header 8, length
}

-- A borrowed inline subarray may become a slice again. Keep its
-- packing marker through field and index projections so a return
-- never exports the temporary frame backing of a short slice.
-- The checked loop iterator uses a local view that never escapes.
-- A view has no owner slot of its own. Its elements still use the
-- source container's stored representation, including held slices.
fn sequence f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let item = p.table.types[op.imm]
  let elem = if op.imm == 0 then input.BYTE else p.table.fields[item.first].ty
  let stride = p.table.types[elem].size
  if s.count == 0 then return false
  var original = s.origin[s.count - 1]
  if p.unpack && (op.imm == 0 || layout.slice p.table op.imm) && !(op.op == input.SLICE && op.id == 1) then {
    original = s.extra[s.count - 1]
    if !holder.unpack f s p (s.count - 1) then return false
  }
  var base = take s
  var n = s.extra[s.count]
  if item.kind == layout.ARRAY then n = literal f s p.table.fields[item.first].offset
  if item.kind == layout.BUFFER || layout.sequence p.table op.imm then {
    let data, length = counted f s base
    base = data
    n = length
  }
  if op.op == input.LEN then {
    put s n
    return true
  }
  if op.op == input.SLICE then {
    if op.id == 1 then putwide s base n else { subrange f s base n stride }
    if original != 0 && layout.slice p.table op.ty then {
      put s original
      put s (literal f s stride)
      return invoke f s p.range 3 input.STR
    }
    return true
  }
  let dst = element f s base n stride
  if op.op == input.LINK_LOAD || op.op == input.LINK_STORE then return link f s dst op
  if op.op == input.STORE then {
    let value = take s
    return holder.store_part f s p dst elem value s.extra[s.count]
  }
  if op.op == input.INDEX_ADDR then put s dst else if !holder.load_part f s p dst elem then return false
  if original != 0 && layout.aggregate p.table elem then s.origin[s.count - 1] = original
  true
}

-- A reference to a plain buffer points at the live header.
-- Replace its contents without changing the caller's address.
fn replace_buffer f ref Func, s ref Builder, stackcopy int, dst int, src int, length int, stride int, from_view bool -> bool = {
  put s dst
  put s src
  put s length
  put s (literal f s stride)
  put s (literal f s (if from_view then 0 else 1))
  invoke f s stackcopy 5 input.UNIT
}

-- Callee slots may be used again at the next call. Materialize the
-- value at its checked destination as soon as its expression finishes.
fn stack f ref Func, s ref Builder, p ref input.Program, ty int, dest int, source int -> bool = {
  if layout.held p.table ty || p.table.types[ty].kind == layout.RECORD || p.table.types[ty].kind == layout.VARIANT then {
    let src = if source < 0 then 0 else take s
    return holder.place f s p ty dest src
  }
  if source >= 0 && (source == 0 || layout.slice p.table source) && !holder.unpack f s p (s.count - 1) then return false
  var data = 0
  var n = 0
  if source >= 0 then {
    data = take s
    n = s.extra[s.count]
    let item = p.table.types[source]
    if item.kind == layout.ARRAY then n = literal f s p.table.fields[item.first].offset
    if item.kind == layout.BUFFER || layout.sequence p.table source then {
      n = read f s data INT
      if item.kind == layout.BUFFER then data = address f s data 8
    }
  }
  if dest > input.STACKS then put s (mapped f s p dest) else {
    put s (home f s (dest - 1))
    if source < 0 then { if !claim f s p.stack 1 ty then return false }
  }
  if source < 0 then {
    store_value f s s.stack[s.count - 1] (literal f s 0)
    return true
  }
  put s data
  put s n
  put s (literal f s p.table.types[layout.element p.table ty].size)
  put s (literal f s (if layout.sequence p.table source then 1 else 0))
  if dest > input.STACKS then invoke f s p.stackcopy 5 ty else claim f s p.fill 5 ty
}

-- Evaluate the new value first. A nested push or trim can
-- change the insertion point and whether the buffer has room.
fn checked_count f ref Func, s ref Builder, header int, capacity int -> int = {
  let n = read f s header INT
  let limit = literal f s capacity
  guard f s (emit f s { op = INBOUNDS, ty = BOOL, a = n, b = limit }) true 8
  n
}

-- Counted buffers have an explicit limit. Growable ones use the cell's
-- data stack guard and first-touch mapping.
-- A reference can target a different task's growable buffer.
fn buffer_op f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let item = p.table.types[op.imm]
  let elem = p.table.fields[item.first]
  if op.op == input.TRIM then {
    if item.kind == layout.GROW then {
      put s (literal f s op.id)
      return invoke f s (if layout.held p.table op.imm then p.reset else p.trim) 2 input.UNIT
    }
    let dst = take s
    store_value f s dst (literal f s 0)
    return true
  }
  let header = take s
  let value = take s
  let second = s.extra[s.count]
  let n = if item.kind == layout.BUFFER then checked_count f s header elem.offset else read f s header INT
  if layout.held p.table op.imm && !holder.room f s p.split header n p.table.types[elem.ty].size then return false
  let base = address f s header 8
  let addr = emit f s { op = (if item.kind == layout.BUFFER then ELEMENT else NEXT), ty = PTR, a = base, b = n, imm = p.table.types[elem.ty].size }
  if item.kind == layout.GROW && !layout.held p.table op.imm then {
    put s addr
    put s (literal f s p.table.types[elem.ty].size)
    if !invoke f s p.claim 2 input.UNIT then return false
  }
  if layout.held p.table op.imm then {
    if !holder.store_part f s p addr elem.ty value second then return false
  } else if !assign f s p addr elem.ty value second then return false
  let end = sum f s n (literal f s 1)
  store_value f s header end
  if layout.slice p.table elem.ty then return holder.load_part f s p addr elem.ty
  put s addr
  true
}

-- Load one root before READY or update it during a transaction.
-- On commit only the last name publishes the transaction.
-- Each executable reserves an equal share for every object root,
-- including bound roots read only by a different entry.
fn root f ref Func, s ref Builder, p ref input.Program, id int, loading bool, left int -> bool = {
  let g = p.globals[id]
  let base = emit f s { op = GLOBAL, ty = PTR, imm = g.offset }
  var place = base
  if g.slot > 0 then {
    if loading then {
      if !holder.place f s p g.ty g.slot 0 then return false
      place = take s
      store_value f s base place
    } else place = read f s base PTR
  }
  let size = if g.slot < 0 then p.objects else p.table.types[g.ty].size
  let remaining = if !loading && p.children then id * input.TYPE_RADIX + left else left
  root_call f s g place size remaining (if loading then p.rootread else p.commit)
}

fn root_call f ref Func, s ref Builder, g input.Global, place int, size int, left int, symbol int -> bool = {
  put s place
  putwide s (emit f s { op = DATA, ty = PTR, imm = g.name }) (literal f s g.length)
  putwide s (emit f s { op = DATA, ty = PTR, imm = g.schema }) (literal f s g.schema_len)
  put s (literal f s size)
  put s (literal f s g.slot)
  put s (literal f s left)
  invoke f s symbol 6 input.UNIT
}

fn global_value f ref Func, s ref Builder, p ref input.Program, op input.Op -> bool = {
  let g = p.globals[op.id]
  let base = emit f s { op = GLOBAL, ty = PTR, imm = g.offset }
  var flag = 0
  if g.ready > 0 then {
    flag = emit f s { op = GLOBAL, ty = PTR, imm = g.ready }
    if op.op != input.INIT_GLOBAL then guard f s (read f s flag BOOL) true (13 + 256 * g.name)
  }
  if g.schema > 0 && layout.slice p.table g.ty then {
    let addr = read f s base PTR
    if op.op == input.SET_GLOBAL then {
      let value = take s
      return holder.store_part f s p addr g.ty value s.extra[s.count]
    }
    return holder.load_part f s p addr g.ty
  }
  let dynamic = layout.dynamic p.table g.ty
  if op.op == input.INIT_GLOBAL || op.op == input.SET_GLOBAL then {
    let value = take s
    if dynamic then store_value f s base value else if !assign f s p base g.ty value s.extra[s.count] then return false
    if flag != 0 && op.op == input.INIT_GLOBAL then store_value f s flag (emit f s { op = CONST, ty = BOOL, imm = 1 })
  } else if dynamic then put s (read f s base PTR) else if op.op == input.GLOBAL_ADDR then put s base else fetch f s p.table base g.ty
  true
}

fn mapped f ref Func, s ref Builder, p ref input.Program, dest int -> int = {
  let g = p.globals[dest - input.STACKS]
  let addr = emit f s { op = GLOBAL, ty = PTR, imm = g.offset }
  read f s addr PTR
}

-- A tuple (possibly nested under Some) has a fixed header and one
-- pointer to each owned buffer or array. Copy the header before
-- changing pointers so the original binding remains usable.
fn tuple_copy f ref Func, s ref Builder, p ref input.Program, ty int, slots u64, old int -> bool = {
  copy_parts f s p.table p.tuple_part p.clear p.move 0 ty slots old
}

fn copy_parts f ref Func, s ref Builder, table ref layout.Table, symbol int, clear int, move int, base int, ty int, slots u64, old int -> bool = {
  let dst = slot f s table.types[ty].size
  let src = take s
  if !transfer_bytes f s dst src table.types[ty].size clear move then return false
  var k = 0
  for part in 0..table.types[ty].parts {
    var parent = ty
    var offset = 0
    var index = part
    var tag = -1
    for _ in 0..layout.TYPES {
      let item = table.types[parent]
      if item.pack == layout.OPTIONAL_PACK then tag = offset
      for j in item.first..item.first + item.count {
        let field = table.fields[j]
        let count = if layout.dynamic table field.ty then 1 else table.types[field.ty].parts
        if index < count then {
          parent = field.ty
          offset = offset + field.offset
          break
        }
        index = index - count
      }
      if layout.dynamic table parent then break
    }
    if !layout.dynamic table parent then return false
    let field = address f s dst offset
    if old == 0 then {
      while k < input.STACKS && slots & u64 1 << u64 k == 0 { k = k + 1 }
      if k == input.STACKS then return false
    }
    if old == 0 then put s (home f s (base + k)) else put s (literal f s 0)
    put s (read f s field PTR)
    let member = table.types[parent]
    let stride = if layout.sequence table parent then table.types[layout.element table parent].size else member.stride
    put s (literal f s stride)
    put s (literal f s member.size)
    put s (if tag < 0 then literal f s 1 else read f s (address f s dst tag) input.BOOL)
    put s (if old == 0 then literal f s 0 else read f s (address f s old offset) PTR)
    if !claim f s symbol 6 parent then return false
    store_value f s field (take s)
    k = k + 1
  }
  put s dst
  true
}

-- A private zero value copied straight into its destination does not
-- need a separate stack allocation. Both calls must have the same
-- constant size and the slot must never be read, written or borrowed
-- elsewhere. Leave the final clear at the copy site, after any effects
-- required to compute the destination or release its previous contents.
-- slot(), a zero, the byte count and the clear are adjacent.
-- Only COPY creates a private snapshot on the operand stack. A
-- binding, in contrast, can be observed on either side of a branch.
-- Trace the final move back through single-use joins and captures.
-- Redirect their writes to the caller's fresh result slot in place,
-- before any cleanup, even when a drop itself branches or loops.
fn copies f ref Func, move int, clear int, captures opt ref arr SLOTS bool, result int, result_size int = {
  var uses = arr SLOTS int
  var alias = arr SLOTS int
  for i in 1..f.nv + 1 {
    alias[i] = i
    let v = f.values[i]
    if v.op == CALL then {
      for j in v.a..v.a + v.b { uses[f.args[j]] = uses[f.args[j]] + 1 }
    } else {
      uses[v.a] = uses[v.a] + 1
      uses[v.b] = uses[v.b] + 1
      if v.op != PHI then uses[v.c] = uses[v.c] + 1
    }
  }
  for i in 1..f.nb + 1 {
    let b = f.blocks[i]
    uses[b.ctrl] = uses[b.ctrl] + 1
  }
  var changed = false
  if result != 0 then {
    var returned = arr SLOTS bool
    returned[result] = true
    var id = f.nv
    while id > 0 {
      let v = f.values[id]
      if v.op == PHI && returned[id] && uses[id] == 1 && v.a < id && v.b < id then {
        returned[v.a] = true
        returned[v.b] = true
      } else if v.op == CALL && v.c == move && v.b == 3 then {
        let dst = f.args[v.a]
        let captured = if let slots = captures then slots[dst] else false
        if dst == result || captured && returned[dst] && uses[dst] == 2 then {
          returned[f.args[v.a + 1]] = true
          if dst != result then {
            alias[dst] = result
            changed = true
          }
        }
      }
      id = id - 1
    }
  }
  for i in 1..f.nv + 1 {
    let v = ref f.values[i]
    if v.op != CALL || v.c != move || v.b != 3 then continue
    let slot = f.args[v.a + 1]
    if result != 0 && alias[slot] == result && alias[f.args[v.a]] == result then {
      alias[i] = v.d
      continue
    }
    if f.values[slot].op != FRAME || uses[slot] != 2 || slot + 3 >= i then continue
    let fill = f.values[slot + 3]
    if fill.op != CALL || fill.c != clear || fill.b != 3 || f.args[fill.a] != slot then continue
    if f.args[fill.a + 1] != slot + 1 || f.args[fill.a + 2] != slot + 2 then continue
    let zero = f.values[slot + 1]
    let bytes = f.values[slot + 2]
    if zero.op != CONST || zero.imm != 0 || uses[slot + 2] != 1 then continue
    let n = f.values[f.args[v.a + 2]]
    if bytes.op != CONST || n.op != CONST || bytes.imm != n.imm then continue
    v.c = clear
    f.args[v.a + 1] = f.args[fill.a + 1]
    alias[slot] = 0
    alias[slot + 2] = 0
    alias[slot + 3] = fill.d
    changed = true
  }
  if !changed then return
  var delta = 0
  for i in 1..f.nv + 1 {
    if alias[i] != i then alias[i] = alias[alias[i]]
    let v = ref f.values[i]
    if v.op != FRAME then continue
    if alias[i] != i then {
      let size = if alias[i] == 0 then f.values[i + 2].imm else result_size
      delta = delta + layout.round size 8
      continue
    }
    v.imm = v.imm - delta
  }
  f.storage = f.storage - delta
  compact f alias[0..alias.len]
}

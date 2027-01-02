-- Write out the turns of short loops, one after the other. What is left
-- of a loop is its head, which ends it. The walk of refine then decides
-- the checks of each turn on their own and forwards what one turn stores
-- to the next.

-- A loop of this many turns or fewer is written out if that makes no more
-- than so many values.
const TURNS int = 16

-- And so many such loops inside each other.
const NESTED int = 2

const WRITTEN int = 256

-- How often the loop runs, if constants decide it. Zero if they do not.
fn turns_of f ref Func, head int, stays bool -> int = {
  let b = f.blocks[head]
  let test = f.values[b.ctrl]
  if test.op < EQ || test.op > GE || f.values[test.b].op != CONST then return 0
  let phi = f.values[test.a]
  if phi.op != PHI || phi.block != head || !input.integer phi.ty || f.values[phi.a].op != CONST then return 0
  let step = f.values[phi.b]
  if step.op != ADD || step.a != test.a || f.values[step.b].op != CONST then return 0
  let by = f.values[step.b].imm
  let stop = f.values[test.b].imm
  var i = f.values[phi.a].imm
  if i < 0 || i > 65535 || by < 1 || by > 65535 || stop < 0 then return 0
  for n in 0..TURNS + 1 {
    if compare test.op i stop != stays then return n
    i = i + by
  }
  0
}

-- The blocks of one turn of a loop and how many values they hold, and what
-- each block and value becomes in the turn that is being written. next
-- holds the values that the head starts the turn after it with.
type Turn = rec
  n int,
  values int,
  list view int,
  block view int,
  value view int,
  next view int

fn renamed map view int, id int -> int = if map[id] == 0 then id else map[id]

-- Gather the blocks of a loop that only its head leaves. A check that
-- fails goes with them. Returns how many
-- values a turn computes, or -1. Constants and joins cost nothing.
fn gather f ref Func, shape ref refine.Shape, turn ref Turn, head int -> int = {
  turn.n = 0
  turn.values = 0
  var size = 0
  for id in 1..shape.inner.len {
    if f.blocks[id].term == 0 then continue
    if shape.outer[id] == head && id != head && shape.inner[id] != head then return -1
    if shape.inner[id] != head then continue
    turn.list[turn.n] = id
    turn.n = turn.n + 1
    if id == head then continue
    let b = f.blocks[id]
    for side in 0..2 {
      let to = if side == 0 then b.yes else b.no
      if to == 0 || shape.inner[to] == head then continue
      let out = f.blocks[to]
      if out.term != TRAP || out.q != 0 then return -1
      turn.list[turn.n] = to
      turn.n = turn.n + 1
    }
  }
  for i in 0..turn.n {
    let b = f.blocks[turn.list[i]]
    turn.values = turn.values + b.end - b.first
    for id in b.first..b.end {
      let op = f.values[id].op
      if op == ELEMENTS then turn.values = turn.values + 1
      if op == CALL then return -1
      if op != CONST && op != PHI then size = size + 1
    }
  }
  size
}

fn short_loops f ref Func -> bool = {
  var found = false
  for id in 2..f.nb + 1 {
    if f.blocks[id].q > 0 && f.blocks[id].term == BRANCH && f.values[f.values[f.blocks[id].ctrl].b].op == CONST then found = true
  }
  if !found then return false
  var words = buffer int
  let used = refine.tables f
  let n = f.nb + 1
  refine.zeros words (used + 3 * n + 2 * LABELS + 2 * SLOTS)
  var s = refine.setup f words[0..used] words[0..0] words[0..0] words[0..0]
  refine.tree f s
  let more = words[used..used + 3 * n]
  var shape = refine.Shape { inner = more[0..n], outer = more[n..2 * n], depth = more[2 * n..3 * n], number = more[0..0], lineup = more[0..0], home = more[0..0] }
  refine.loops f s shape
  let tables = words[used + 3 * n..words.len]
  let values = tables[2 * LABELS..tables.len]
  var turn = Turn { list = tables[0..LABELS], block = tables[LABELS..2 * LABELS], value = values[0..SLOTS], next = values[SLOTS..2 * SLOTS] }
  var changed = false
  for head in 2..n {
    let b = f.blocks[head]
    if b.term != BRANCH || shape.inner[head] != head || b.q == head || b.yes == b.no then continue
    let stays = shape.inner[b.yes] == head
    if stays == (shape.inner[b.no] == head) then continue
    let count = turns_of f head stays
    if count == 0 then continue
    let size = gather f shape turn head
    if size < 0 || size * count > WRITTEN || f.nv + turn.values * count > VALUES / 2 || f.nb + turn.n * count > BLOCKS / 2 then continue
    write f turn head count stays
    changed = true
  }
  if !changed then return false
  reachable f
  simplify f
  while merge f { reachable f }
  sweep f
  true
}

-- Write out the turns of one loop. Each turn names its values before
-- anything refers to them. The values of the head change all at once,
-- since one can be the next of another. The elements of a packed slice
-- are in a place of the frame, and each turn gets its own.
fn write f ref Func, turn ref Turn, head int, count int, stays bool = {
  let b = f.blocks[head]
  let latch = b.q
  var entry = b.p
  for id in 1..f.nv + 1 { turn.value[id] = 0 }
  for id in 1..f.nb + 1 { turn.block[id] = 0 }
  for id in b.first..b.end {
    if f.values[id].op != PHI then break
    turn.value[id] = f.values[id].a
  }
  for _ in 0..count {
    var at_value = f.nv + 1
    for i in 0..turn.n {
      let id = turn.list[i]
      turn.block[id] = f.nb + 1 + i
      let was = f.blocks[id]
      for k in was.first..was.end {
        if id == head && f.values[k].op == PHI then continue
        if f.values[k].op == ELEMENTS then at_value = at_value + 1
        turn.value[k] = at_value
        at_value = at_value + 1
      }
    }
    let first_block = f.nb
    f.nb = f.nb + turn.n
    enters f entry head turn.block[head]
    for i in 0..turn.n {
      let id = turn.list[i]
      let to = first_block + 1 + i
      var copied = f.blocks[id]
      copied.first = f.nv + 1
      for k in f.blocks[id].first..f.blocks[id].end {
        var v = f.values[k]
        if id == head && v.op == PHI then continue
        v.a = renamed turn.value v.a
        v.b = renamed turn.value v.b
        if v.op == PHI then {
          v.c = turn.block[v.c]
          v.d = turn.block[v.d]
        } else {
          v.c = renamed turn.value v.c
          v.d = renamed turn.value v.d
        }
        v.block = to
        if v.op == ELEMENTS then {
          add f { op = FRAME, ty = PTR, imm = f.storage, block = to, site = v.site }
          f.storage = f.storage + 16
          v.c = f.nv
        }
        add f v
      }
      copied.end = f.nv + 1
      copied.ctrl = renamed turn.value copied.ctrl
      copied.mem = renamed turn.value copied.mem
      f.reasons[to] = f.reasons[id]
      f.origins[to] = f.origins[id]
      f.lengths[to] = renamed turn.value f.lengths[id]
      if id == head then {
        copied.p = entry
        copied.q = 0
        copied.term = JUMP
        copied.yes = turn.block[if stays then copied.yes else copied.no]
        copied.no = 0
        copied.ctrl = 0
      } else {
        copied.p = turn.block[copied.p]
        copied.q = turn.block[copied.q]
        copied.yes = if copied.yes == head then head else turn.block[copied.yes]
        copied.no = if copied.no == head then head else turn.block[copied.no]
      }
      f.blocks[to] = copied
    }
    entry = turn.block[latch]
    for id in b.first..b.end {
      if f.values[id].op != PHI then break
      turn.next[id] = renamed turn.value f.values[id].b
    }
    for id in b.first..b.end {
      if f.values[id].op != PHI then break
      turn.value[id] = turn.next[id]
    }
  }
  let end = ref f.blocks[head]
  end.p = entry
  end.q = 0
  end.term = JUMP
  end.yes = if stays then end.no else end.yes
  end.no = 0
  end.ctrl = 0
  for id in b.first..b.end {
    let v = ref f.values[id]
    if v.op != PHI then break
    v.a = turn.value[id]
    v.b = 0
    v.c = entry
    v.d = 0
  }
}

fn add f ref Func, v Value = {
  f.nv = f.nv + 1
  if f.nv < f.values.len then f.values[f.nv] = v else push f.values v
}

-- Send the edge from a block to another place.
fn enters f ref Func, from_block int, was int, now int = {
  let b = ref f.blocks[from_block]
  if b.yes == was then b.yes = now else b.no = now
}

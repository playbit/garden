-- Values interfere when writing one would destroy a live copy of
-- another. A phi reads on its incoming edge and writes at block entry.
const SLOTS int = ssa.VALUES + 1

const LABELS int = ssa.BLOCKS + 1
const WORDS int = (SLOTS + 63) / 64

type Set = arr WORDS u64

fn add s view u64, v int = { if v != 0 then s[v / 64] = s[v / 64] | u64 1 << u64 (v % 64) }
fn has s view u64, v int -> bool = s[v / 64] & u64 1 << u64 (v % 64) != 0

-- Return limit when no live ID remains. Skip empty words before
-- inspecting individual bits, including the prefix already visited.
fn member s view u64, start int, limit int -> int = {
  var i = start
  while i < limit {
    var bits = s[i / 64] >> u64 (i % 64)
    if bits != 0 then {
      while bits & 1 == 0 {
        bits = bits >> 1
        i = i + 1
      }
      if i < limit then return i
      break
    }
    i = (i / 64 + 1) * 64
  }
  limit
}

-- A folded value is made where it is used and has no register.
fn need live view u64, folded view bool, v int = { if !folded[v] then add live v }

fn third op int -> bool = op == ssa.STORE || op == ssa.ACAS || op == ssa.UPDATE || op == ssa.ELEMENTS

fn edge live view u64, f ref ssa.Func, inputs view Set, folded view bool, pred int, target int = {
  if target == 0 then return
  for i in 0..f.nv / 64 + 1 { live[i] = live[i] | inputs[target][i] }
  let block = f.blocks[target]
  for n in block.first..block.end {
    let v = f.values[n]
    if v.op != ssa.PHI then break
    if v.ty != ssa.MEM then need live folded (if block.p == pred then v.a else v.b)
  }
}

-- The target owns register masks and call clobbers. Locations 64 and
-- above are spill slots. Each slot lives for one SSA definition.
const FIRST_SLOT int = 64

const LOCATIONS int = FIRST_SLOT + SLOTS

type Plan = rec
  available u64,
  clobber u64,
  spill bool,
  slots int,
  forced arr SLOTS u64,
  tied arr SLOTS int,
  folded arr SLOTS bool,
  loc arr SLOTS int

type Flow = rec
  inputs view Set,
  graph view Set,
  folded view bool,
  across Set

-- All phi destinations, even unused ones, are written simultaneously.
fn walk f ref ssa.Func, flow ref Flow, build bool, id int -> bool = {
  let block = f.blocks[id]
  var live = arr WORDS u64
  edge live f flow.inputs flow.folded id block.yes
  edge live f flow.inputs flow.folded id block.no
  need live flow.folded block.ctrl
  need live flow.folded f.lengths[id]
  var i = block.end
  while i > block.first {
    i = i - 1
    let v = f.values[i]
    live[i / 64] = live[i / 64] & (0xffffffffffffffff ^ u64 1 << u64 (i % 64))
    if build && v.ty != ssa.MEM && !flow.folded[i] then {
      if v.op == ssa.PHI then {
        for j in block.first..i { if f.values[j].ty != ssa.MEM then add live j }
      }
      var j = member live 1 (f.nv + 1)
      while j <= f.nv {
        add flow.graph[i] j
        add flow.graph[j] i
        j = member live (j + 1) (f.nv + 1)
      }
    }
    if v.op == ssa.CALL then {
      if build then { for k in 0..f.nv / 64 + 1 { flow.across[k] = flow.across[k] | live[k] } }
      for k in 0..v.b { need live flow.folded f.args[v.a + k] }
    } else if v.op != ssa.PHI && v.op != ssa.MEMRESULT then {
      need live flow.folded v.a
      need live flow.folded v.b
      if third v.op then need live flow.folded v.c
    }
  }
  var changed = false
  for j in 0..f.nv / 64 + 1 {
    if flow.inputs[id][j] != live[j] then changed = true
    flow.inputs[id][j] = live[j]
  }
  changed
}

-- Monotone propagation. Every live value has a simple path to a use
-- with at most nb blocks. One extra sweep observes convergence.
fn analyze f ref ssa.Func, flow ref Flow -> bool = {
  for pass in 0..f.nb + 1 {
    var changed = false
    for k in 0..f.nb { if walk f flow false (f.nb - k) then changed = true }
    if !changed then break
    if pass == f.nb then return false
  }
  for i in 1..f.nb + 1 { if walk f flow true i then return false }
  true
}

fn bit r int -> u64 = u64 1 << u64 r

fn nextuse f ref ssa.Func, pos int, id int -> int = {
  for j in pos..f.nv + 1 {
    let v = f.values[j]
    if v.op == ssa.CALL then {
      for k in 0..v.b { if f.args[v.a + k] == id then return j }
    } else if v.a == id || v.b == id || third v.op && v.c == id then return j
    if f.blocks[v.block].ctrl == id || f.lengths[v.block] == id then return j
  }
  f.nv + 1
}

-- Reassign a previously colored value to a spill slot only if this
-- frees its register for the new definition on *all* paths.
fn evict f ref ssa.Func, p ref Plan, flow ref Flow, i int, allowed u64 -> bool = {
  var victim = i
  var far = if p.forced[i] == 0 && p.tied[i] == 0 then nextuse f i i else -1
  for j in 1..i {
    let r = p.loc[j]
    if r >= FIRST_SLOT || !has flow.graph[i] j || allowed & bit r == 0 || p.forced[j] != 0 || p.tied[j] != 0 then continue
    let distance = nextuse f i j
    if distance <= far then continue
    var ok = true
    for k in 1..i {
      if p.tied[k] == j || k != j && p.loc[k] == r && has flow.graph[i] k then ok = false
    }
    if ok then {
      victim = j
      far = distance
    }
  }
  if far < 0 then return false
  p.loc[i] = p.loc[victim]
  p.loc[victim] = FIRST_SLOT + p.slots
  p.slots = p.slots + 1
  true
}

-- Replay every scheduled use against the value currently occupying
-- each register and slot. At an exit include all edge reads before
-- parallel copies, including the loop latch's back edge.
fn audit f ref ssa.Func, p ref Plan, flow ref Flow -> bool = {
  var held = arr LOCATIONS int
  for id in 1..f.nb + 1 {
    for r in 0..FIRST_SLOT + p.slots { held[r] = 0 }
    let block = f.blocks[id]
    var j = member flow.inputs[id] 1 (f.nv + 1)
    while j <= f.nv {
      if held[p.loc[j]] != 0 then return false
      held[p.loc[j]] = j
      j = member flow.inputs[id] (j + 1) (f.nv + 1)
    }
    for i in block.first..block.end {
      let v = f.values[i]
      if v.op == ssa.CALL then {
        for k in 0..v.b {
          let arg = f.args[v.a + k]
          if !p.folded[arg] && held[p.loc[arg]] != arg then return false
        }
        for r in 0..FIRST_SLOT { if p.clobber & bit r != 0 then held[r] = 0 }
      } else if v.op != ssa.PHI && v.op != ssa.MEMRESULT then {
        if v.a != 0 && !p.folded[v.a] && held[p.loc[v.a]] != v.a || v.b != 0 && !p.folded[v.b] && held[p.loc[v.b]] != v.b then return false
        if third v.op && v.c != 0 && !p.folded[v.c] && held[p.loc[v.c]] != v.c then return false
      }
      if v.ty == ssa.MEM || p.folded[i] then continue
      let r = p.loc[i]
      if p.forced[i] != 0 && (r >= FIRST_SLOT || p.forced[i] & bit r == 0) then return false
      if p.tied[i] != 0 && r != p.loc[p.tied[i]] then return false
      held[r] = i
    }
    var live = arr WORDS u64
    edge live f flow.inputs flow.folded id block.yes
    edge live f flow.inputs flow.folded id block.no
    need live flow.folded block.ctrl
    need live flow.folded f.lengths[id]
    j = member live 1 (f.nv + 1)
    while j <= f.nv {
      if held[p.loc[j]] != j then return false
      j = member live (j + 1) (f.nv + 1)
    }
  }
  true
}

-- The register that would save a copy. A phi shares one with what flows
-- into it, and a conversion that has nothing to check with its operand.
fn wanted f ref ssa.Func, p ref Plan, joins view int, i int -> u64 = {
  let v = f.values[i]
  var want = u64 0
  if joins[i] != 0 then want = taken p joins[i]
  if v.op == ssa.PHI then {
    want = want | taken p v.a | taken p v.b
  } else if v.op == ssa.CONVERT || v.op == ssa.EXTEND then want = want | taken p v.a
  want
}

fn taken p ref Plan, id int -> u64 = if p.loc[id] != 0 && p.loc[id] < FIRST_SLOT && !p.folded[id] then bit p.loc[id] else u64 0

-- The interference matrix grows quadratically. Allocate only the
-- rows this function needs, on a data stack.
fn allocate f ref ssa.Func, p ref Plan -> bool = {
  var joins = arr SLOTS int
  for i in 1..f.nv + 1 {
    let v = f.values[i]
    if v.op == ssa.PHI && v.ty != ssa.MEM then {
      if joins[v.a] == 0 then joins[v.a] = i
      if joins[v.b] == 0 then joins[v.b] = i
    }
  }
  var rows = buffer Set
  for _ in 0..f.nv + f.nb + 2 { push rows (arr WORDS u64) }
  var flow = Flow { inputs = rows[0..f.nb + 1], graph = rows[f.nb + 1..rows.len], folded = p.folded[0..SLOTS] }
  if !analyze f flow then return false
  for i in 1..f.nv + 1 {
    if f.values[i].ty == ssa.MEM || p.folded[i] then continue
    var allowed = if p.forced[i] != 0 then p.forced[i] else p.available
    if p.tied[i] != 0 then {
      let src = p.tied[i]
      if src >= i || p.loc[src] >= FIRST_SLOT then return false
      allowed = allowed & bit p.loc[src]
    }
    if has flow.across i then allowed = allowed & (0xffffffffffffffff ^ p.clobber)
    var free = allowed
    var j = member flow.graph[i] 1 i
    while j < i {
      if p.loc[j] < FIRST_SLOT then free = free & (0xffffffffffffffff ^ bit p.loc[j])
      j = member flow.graph[i] (j + 1) i
    }
    if free == 0 then {
      if !p.spill || !evict f p flow i allowed then return false
      continue
    }
    let want = free & wanted f p joins[0..SLOTS] i
    if want != 0 then free = want
    var r = 0
    while free & 1 == 0 {
      r = r + 1
      free = free >> 1
    }
    p.loc[i] = r
  }
  audit f p flow
}

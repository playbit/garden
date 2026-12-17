-- Values interfere when writing one would destroy a live copy of
-- another. A phi reads on its incoming edge and writes at block entry.
const SLOTS int = ssa.VALUES + 1

const LABELS int = ssa.BLOCKS + 1
const WORDS int = (SLOTS + 63) / 64

type Set = arr WORDS u64

fn add s view u64, v int = { if v != 0 then s[v / 64] = s[v / 64] | u64 1 << u64 (v % 64) }
fn has s view u64, v int -> bool = s[v / 64] & u64 1 << u64 (v % 64) != 0

fn edge live view u64, f ref ssa.Func, inputs view Set, pred int, target int = {
  if target == 0 then return
  for i in 0..WORDS { live[i] = live[i] | inputs[target][i] }
  let block = f.blocks[target]
  for n in block.first..block.end {
    let v = f.values[n]
    if v.op != ssa.PHI then break
    if v.ty != ssa.MEM then add live (if block.p == pred then v.a else v.b)
  }
}

-- All phi destinations, even unused ones, are written simultaneously.
fn walk f ref ssa.Func, inputs view Set, graph view Set, build bool, id int -> bool = {
  let block = f.blocks[id]
  var live = arr WORDS u64
  edge live f inputs id block.yes
  edge live f inputs id block.no
  add live block.ctrl
  var i = block.end
  while i > block.first {
    i = i - 1
    let v = f.values[i]
    live[i / 64] = live[i / 64] & (0xffffffffffffffff ^ u64 1 << u64 (i % 64))
    if build && v.ty != ssa.MEM then {
      if v.op == ssa.PHI then {
        for j in block.first..i { if f.values[j].ty != ssa.MEM then add live j }
      }
      for j in 1..f.nv + 1 {
        if has live j then {
          add graph[i] j
          add graph[j] i
        }
      }
    }
    if v.op != ssa.PHI then {
      add live v.a
      add live v.b
      if v.op == ssa.STORE then add live v.c
    }
  }
  var changed = false
  for j in 0..WORDS {
    if inputs[id][j] != live[j] then changed = true
    inputs[id][j] = live[j]
  }
  changed
}

-- Monotone propagation. Every live value has a simple path to a use
-- with at most nb blocks. One extra sweep observes convergence.
fn allocate f ref ssa.Func, loc view int, available u64 -> bool = {
  var inputs = arr LABELS Set
  var graph = arr SLOTS Set
  for pass in 0..f.nb + 1 {
    var changed = false
    for k in 0..f.nb { if walk f inputs graph false (f.nb - k) then changed = true }
    if !changed then break
    if pass == f.nb then return false
  }
  for i in 1..f.nb + 1 { assert !walk f inputs graph true i }
  for i in 1..f.nv + 1 {
    let v = f.values[i]
    if v.ty == ssa.MEM || v.op == ssa.ARG then continue
    var free = available
    for j in 1..i {
      if has graph[i] j then free = free & (0xffffffffffffffff ^ u64 1 << u64 loc[j])
    }
    if free == 0 then return false
    var r = 0
    while free & 1 == 0 {
      r = r + 1
      free = free >> 1
    }
    loc[i] = r
  }
  true
}

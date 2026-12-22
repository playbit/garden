type Identity = rec member u32, digest arr 32 byte

-- Hash checked bodies dependency first. A reference is a position
-- between bytes, so no digest-sized hole is needed while writing.
const UNIT int = 256

const MAX_BYTES int = 2 * lex.SOURCE_MAX

-- low becomes 0xffffffff after the component is hashed.
type Node = rec
  start u32,
  end u32,
  first u32,
  stop u32,
  index u32,
  low u32,
  cursor u32,
  member byte,
  contextual byte,
  entry u16,
  digest arr 32 byte

type Edge = rec pos u32, target u32

type Graph = rec
  memory cap Memory,
  nodes view Node in memory,
  links cap Memory,
  edges view Edge in links,
  count int,
  overflow bool,
  data buffer byte

type Scratch = rec used int, bytes buffer byte

-- A node is 16 words and a reference is two.
fn create nodes int, edges int -> Graph = {
  let memory = try memcreate ((nodes * 64 + 4095) / 4096 * 4096)
  let items = try map Node memory
  let links = try memcreate (if edges == 0 then 4096 else (edges * 8 + 4095) / 4096 * 4096)
  let refs = try map Edge links
  Graph { memory = memory, nodes = items, links = links, edges = refs }
}

fn begin g ref Graph, id u32 = {
  g.nodes[int id].start = u32 g.data.len
  g.nodes[int id].first = u32 g.count
}

fn finish g ref Graph, id u32 = {
  g.nodes[int id].end = u32 g.data.len
  g.nodes[int id].stop = u32 g.count
}

fn put g ref Graph, b byte = {
  if g.data.len == MAX_BYTES then g.overflow = true else push g.data b
}

fn word g ref Graph, n u32 = { for i in 0..4 { put g (byte (n >> u32 i * 8 & 255)) } }
fn wide g ref Graph, n u64 = { for i in 0..8 { put g (byte (n >> u64 i * 8 & 255)) } }

fn edge g ref Graph, target u32 = {
  if g.count == g.edges.len || g.count == 524288 then {
    g.overflow = true
    return
  }
  g.edges[g.count] = Edge { u32 g.data.len, target }
  g.count = g.count + 1
}

fn add buf ref Scratch, value byte = {
  if buf.used == buf.bytes.len then push buf.bytes value else buf.bytes[buf.used] = value
  buf.used = buf.used + 1
}

fn number buf ref Scratch, n u32 = { for i in 0..4 { add buf (byte (n >> u32 i * 8 & 255)) } }

-- Nodes outside the current component already have their final
-- digests. Inside it use a placeholder, the previous round or a class.
type Mode = enum#byte Placeholder#0 | Previous#1 | Class#2

-- Persistent keys are relative to the program namespace. The
-- entry index is one-based, including programs in the root namespace.
fn feed g ref Graph, tree ref types.Source, buf ref Scratch, id u32, mode Mode = {
  let n = g.nodes[int id]
  if n.contextual != 0 && n.entry != 0 then {
    let d = tree.definitions[int n.entry - 1]
    var end = d.end
    while end > d.name && tree.input.source[end - 1] != 46 { end = end - 1 }
    if end > d.name then end = end - 1
    add buf 0xf0
    number buf (u32 (end - d.name))
    for i in d.name..end { add buf tree.input.source[i] }
  }
  var pos = int n.start
  for i in int n.first..int n.stop {
    let e = g.edges[i]
    for j in pos..int e.pos { add buf g.data[j] }
    pos = int e.pos
    let t = g.nodes[int e.target]
    if t.low == 0xffffffff || mode == Previous then {
      add buf (if t.low == 0xffffffff then 0 else 2)
      for b in t.digest { add buf b }
    } else {
      add buf 1
      number buf (if mode == Placeholder then 0xffffffff else u32 t.member)
    }
  }
  for j in pos..int n.end { add buf g.data[j] }
}

fn body g ref Graph, tree ref types.Source, buf ref Scratch, id u32, prefix byte, mode Mode -> arr 32 byte = {
  buf.used = 0
  add buf prefix
  feed g tree buf id mode
  sha256 buf.bytes[0..buf.used]
}

fn compare a str, b str -> int = {
  for i in 0..32 { if a[i] != b[i] then return int a[i] - int b[i] }
  0
}

-- After k rounds, members indistinguishable by structure have the
-- same digest. Hash one representative per class in digest order.
fn cycle g ref Graph, tree ref types.Source, buf ref Scratch, members view u32 = {
  var next = arr 256 arr 32 byte
  for id in members {
    let digest = body g tree buf id 0x13 Placeholder
    g.nodes[int id].digest = digest
  }
  for _ in 0..members.len {
    for i in 0..members.len { next[i] = body g tree buf members[i] 0x13 Previous }
    for i in 0..members.len { g.nodes[int members[i]].digest = next[i] }
  }
  for i in 1..members.len {
    let id = members[i]
    var j = i
    while j > 0 && compare g.nodes[int members[j - 1]].digest g.nodes[int id].digest > 0 {
      members[j] = members[j - 1]
      j = j - 1
    }
    members[j] = id
  }
  var count = u32 0
  for i in 0..members.len {
    let id = int members[i]
    if i == 0 || compare g.nodes[id].digest g.nodes[int members[i - 1]].digest != 0 then count = count + 1
    g.nodes[id].member = byte (count - 1)
  }
  buf.used = 0
  add buf 0x11
  number buf count
  var index = u32 0
  for id in members {
    if u32 g.nodes[int id].member == index then {
      feed g tree buf id Class
      index = index + 1
    }
  }
  let unit = sha256 buf.bytes[0..buf.used]
  for id in members {
    var data = arr 37 byte
    data[0] = 0x12
    for i in 0..32 { data[i + 1] = unit[i] }
    store data 33 (u32 g.nodes[int id].member)
    g.nodes[int id].digest = sha256 data
  }
}

-- Iterative Tarjan walk. A discovered, unfinished node is on the
-- component stack. Its cursor preserves the next edge on descent.
-- All members of a cycle reach the same contextual dependencies.
-- Outside the component, dependency nodes have already finished.
fn compute g ref Graph, tree ref types.Source, root u32 -> arr 32 byte, str = {
  if g.overflow then return arr 32 byte, "code hash input too large"
  var buf = Scratch { }
  var path = buffer u32
  var stack = buffer u32
  var depth = 1
  var top = 0
  var serial = u32 0
  push path root
  while depth != 0 {
    let id = int path[depth - 1]
    if g.nodes[id].index == 0 then {
      serial = serial + 1
      g.nodes[id].index = serial
      g.nodes[id].low = serial
      g.nodes[id].cursor = g.nodes[id].first
      if top == stack.len then push stack (u32 id) else stack[top] = u32 id
      top = top + 1
    }
    let n = g.nodes[id]
    if n.cursor < n.stop then {
      g.nodes[id].cursor = n.cursor + 1
      let t = g.edges[int n.cursor].target
      let child = g.nodes[int t]
      if child.index == 0 then {
        if depth == path.len then push path t else path[depth] = t
        depth = depth + 1
      } else if child.low != 0xffffffff && child.index < n.low then g.nodes[id].low = child.index
      continue
    }
    depth = depth - 1
    if n.low < n.index then {
      let parent = int path[depth - 1]
      if n.low < g.nodes[parent].low then g.nodes[parent].low = n.low
      continue
    }
    let end = top
    while top != 0 {
      top = top - 1
      if int stack[top] == id then break
    }
    if end - top > UNIT then return arr 32 byte, "more than 256 definitions reach each other in one cycle"
    var contextual = false
    for j in top..end {
      let item = g.nodes[int stack[j]]
      if item.contextual != 0 then contextual = true
      if contextual then break
      for k in int item.first..int item.stop {
        if g.nodes[int g.edges[k].target].contextual != 0 then contextual = true
      }
    }
    if contextual then { for j in top..end { g.nodes[int stack[j]].contextual = 1 } }
    var cyclic = end - top > 1
    for i in int n.first..int n.stop { if int g.edges[i].target == id then cyclic = true }
    if cyclic then cycle g tree buf stack[top..end] else {
      let digest = body g tree buf (u32 id) 0x10 Placeholder
      g.nodes[id].digest = digest
    }
    for j in top..end { g.nodes[int stack[j]].low = 0xffffffff }
  }
  g.nodes[int root].digest, ""
}

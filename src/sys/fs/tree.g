-- A node has a stable slot and ID. A binding keeps its name and parent for
-- its whole lifetime, including after retirement. Sorted sibling chains
-- contain all versions so a list cursor can finish at its pinned generation.
const NODES int = 4096

type Node = rec
  id int,
  binding int,
  born int,
  head int,
  content int,
  child int

type Binding = rec
  node int,
  parent int,
  name buffer 255 byte,
  born int,
  retired int,
  sibling int

global nodes buffer NODES Node

-- One initial binding per non-root node and at most one more per move.
const BINDINGS int = NODES + GENERATIONS

global bindings buffer BINDINGS Binding

fn byid id int -> int = {
  for i in 0..nodes.len { if nodes[i].id == id then return i }
  -1
}

-- Reaching the permanent root proves both the grant and node are live.
-- Retiring a subtree root hides the entire observed containment chain.
fn access scope int, node int -> std.fs.Status = {
  var i = node
  var within = false
  while i >= 0 {
    if i == scope then within = true
    if i == 0 then return if within then std.fs.Ok else std.fs.Denied
    let b = ref bindings[nodes[i].binding]
    if b.retired != 0 then return std.fs.Missing
    i = b.parent
  }
  std.fs.Missing
}

fn child parent int, name str -> int = {
  var i = nodes[parent].child
  while i != 0 {
    let b = ref bindings[i]
    let order = resolver.names.compare b.name name
    if order > 0 then break
    if order == 0 && b.retired == 0 then return b.node
    i = b.sibling
  }
  -1
}

fn visible start int, generation int -> int = {
  var i = start
  while i != 0 {
    let b = ref bindings[i]
    if b.born <= generation && (b.retired == 0 || generation < b.retired) then break
    i = b.sibling
  }
  i
}

fn endof path str, start int -> int = {
  var end = start
  while end < path.len && path[end] != 47 { end = end + 1 }
  end
}

-- Validate the entire supplied path, even the suffix of an absent binding.
fn components path str -> int = {
  if path.len == 0 || path.len > std.fs.PATH_MAX then return 0
  var count = 0
  var start = 0
  loop {
    let end = endof path start
    if !resolver.names.component path[start..end] then return 0
    count = count + 1
    if end == path.len then return count
    start = end + 1
  }
  0
}

-- Return the parent of the first missing component (or the leaf), its
-- child slot, and the start of that component in the validated path.
fn locate root int, path str -> int, int, int = {
  var parent = root
  var start = 0
  loop {
    let end = endof path start
    let node = child parent path[start..end]
    if node < 0 || end == path.len then return parent, node, start
    parent = node
    start = end + 1
  }
  return -1, -1, 0
}

fn infoat node int, generation int -> std.fs.FileInfo = {
  let n = ref nodes[node]
  var head = n.head
  while head > generation { head = history[head - 1].previous }
  if head != 0 then return history[head - 1].info
  var info = std.fs.FileInfo { filesystem = filesystem, file = n.id }
  if n.born != 0 then info.revision = history[n.born - 1].info.revision
  info
}

fn bind node int, parent int, name str = {
  var prev = 0
  var next = nodes[parent].child
  while next != 0 && resolver.names.compare bindings[next].name name < 0 {
    prev = next
    next = bindings[next].sibling
  }
  let index = bindings.len
  var b = Binding { node = node, parent = parent, born = history.len + 1, sibling = next }
  for c in name { push b.name c }
  push bindings b
  nodes[node].binding = index
  if prev == 0 then nodes[parent].child = index else bindings[prev].sibling = index
}

-- Every name and ID was checked before the commit. Replay reconstructs
-- exactly the same sibling links and per-file revision chain as close.
fn apply parent int, path str, first int, saved ref Saved = {
  var node = parent
  if first == 0 then node = child parent path else {
    var start = 0
    var id = first
    loop {
      let end = endof path start
      let p = node
      node = nodes.len
      push nodes Node { id = id, born = history.len + 1 }
      bind node p path[start..end]
      if end == path.len then break
      start = end + 1
      id = id + 1
    }
    if id >= nextid && first <= lastid then nextid = (if id < lastid then id else lastid) + 1
  }
  saved.previous = nodes[node].head
  nodes[node].content = history.len + 1
  nodes[node].head = history.len + 1
  push history (copy saved)
}

-- parent == -1 denotes recursive deletion. The caller resolved all
-- destination prefixes from a live handle before supplying the final leaf.
fn bindingcheck scope int, node int, parent int, occupied int, mode int -> std.fs.Status = {
  if node < 0 then return std.fs.Missing
  if node == 0 then return std.fs.Denied
  let binding = ref bindings[nodes[node].binding]
  if binding.retired != 0 then return std.fs.Missing
  let source = access scope binding.parent
  if source != std.fs.Ok then return source
  if parent < 0 then return std.fs.Ok
  let destination = access scope parent
  if destination != std.fs.Ok then return destination
  if access node parent == std.fs.Ok then return std.fs.Cycle
  if occupied >= 0 && (mode == std.fs.EXCLUSIVE || occupied != node && visible nodes[occupied].child history.len != 0) then return std.fs.Occupied
  std.fs.Ok
}

fn mutate saved ref Saved, stamp std.fs.Token, node int, parent int, name str, occupied int = {
  saved.info = infoat node history.len
  if parent < 0 then {
    bindings[nodes[node].binding].retired = history.len + 1
  } else if occupied != node then {
    if occupied >= 0 then bindings[nodes[occupied].binding].retired = history.len + 1
    bindings[nodes[node].binding].retired = history.len + 1
    bind node parent name
    saved.info.revision = stamp
    saved.previous = nodes[node].head
    nodes[node].head = history.len + 1
  }
  push history (copy saved)
}

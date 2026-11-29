-- Append-only bindings. Slot zero is the permanent root. Child and sibling
-- links use zero for end and are ordered by the original UTF-8 name bytes.
const NODES int = 4096

type Node = rec
  id int,
  parent int,
  name buffer 255 byte,
  born int,
  head int,
  child int,
  sibling int

global nodes buffer NODES Node

fn byid id int -> int = {
  for i in 0..nodes.len { if nodes[i].id == id then return i }
  -1
}

fn covers scope int, node int -> bool = {
  var i = node
  while i > scope { i = nodes[i].parent }
  i == scope
}

fn child parent int, name str -> int = {
  var i = nodes[parent].child
  while i != 0 {
    let order = resolver.names.compare nodes[i].name name
    if order == 0 then return i
    if order > 0 then break
    i = nodes[i].sibling
  }
  -1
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

fn birth parent int, name str, id int -> int = {
  let index = nodes.len
  var prev = 0
  var next = nodes[parent].child
  while next != 0 && resolver.names.compare nodes[next].name name < 0 {
    prev = next
    next = nodes[next].sibling
  }
  var n = Node { id = id, parent = parent, born = history.len + 1, sibling = next }
  for b in name { push n.name b }
  push nodes n
  if prev == 0 then nodes[parent].child = index else nodes[prev].sibling = index
  index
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
      node = birth node path[start..end] id
      if end == path.len then break
      start = end + 1
      id = id + 1
    }
    if id >= nextid && first <= lastid then nextid = (if id < lastid then id else lastid) + 1
  }
  saved.node = node
  saved.previous = nodes[node].head
  nodes[node].head = history.len + 1
  push history (copy saved)
}

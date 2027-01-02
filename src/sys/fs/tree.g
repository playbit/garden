-- A node has a stable slot and ID. A binding keeps its name and parent for
-- its whole lifetime, including after retirement. Sorted sibling chains
-- contain all versions so a list cursor can finish at its pinned generation.

-- The files and folders of a filesystem or of one branch, with its root.
const FILES int = 16384

-- The open versions of a project share these. Nine, all that the sessions
-- beside the catalogue can show, fit with up to 7,281 files and folders each,
-- and four of the largest. A file takes about 1.5 KB in each. The tables grow with
-- what is there, and a small project pays for no more.
const POOL int = 4 * FILES

-- A project's catalogue holds its root, Main and as many other entries as
-- there can be records, closed ones included. An open branch takes no node of
-- that part.
const CATALOGUE int = GENERATIONS + 2

const NODES int = POOL + CATALOGUE

-- Each open view of the journal is a tree of its own in one shared pool.
-- Its root has File ID 1. View zero is the mounted filesystem.
type Node = rec
  view int,
  id int,
  binding int,
  head int,
  content int,
  aliasversion int,
  child int,
  next int

type Binding = rec
  node int,
  parent int,
  name buffer 255 byte,
  born int,
  retired int,
  previous int,
  sibling int

global nodes buffer Node

-- The first node of each bucket, plus one. Next leads to the others.
const BUCKETS int = 4096

global first arr BUCKETS int

fn bucket view int, id int -> int = int ((u64 id ^ u64 view << 8) % u64 BUCKETS)

-- One initial binding per non-root node and one more per move. A merge that
-- moves many files of an open branch can run out until a view closes.
const BINDINGS int = NODES + GENERATIONS

global bindings buffer Binding

-- A closed view gives its slots back. A free node or binding has ID or
-- node zero, and its binding or previous field links the next, plus one.
type Free = rec
  node int,
  nodes int,
  binding int,
  bindings int

global free Free

-- The files and bindings that the tables still have room for. The catalogue of a
-- project has its own part, and all open branches share the rest. A branch can
-- have less room left of its own, which a save finds out in settle, since a
-- deleted file keeps its place here while the branch is open.
fn spare view int -> int, int = {
  let catalogue = if collection.active then used 0 else 0
  let most = if collection.active then POOL else FILES
  let left = if collection.active && view == 0 then CATALOGUE - catalogue else most + catalogue - nodes.len + free.nodes
  return left, BINDINGS - bindings.len + free.bindings
}

fn used view int -> int = {
  var n = 0
  for node in nodes { if node.id != 0 && node.view == view then n = n + 1 }
  n
}

fn addnode view int, id int -> int = {
  let b = bucket view id
  let node = Node { view = view, id = id, next = first[b] }
  var i = nodes.len
  if free.node == 0 then push nodes node else {
    i = free.node - 1
    free.node = nodes[i].binding
    free.nodes = free.nodes - 1
    nodes[i] = node
  }
  first[b] = i + 1
  i
}

fn addbinding b ref Binding -> int = {
  if free.binding == 0 then {
    push bindings (copy b)
    return bindings.len - 1
  }
  let i = free.binding - 1
  free.binding = bindings[i].previous
  free.bindings = free.bindings - 1
  bindings[i] = copy b
  i
}

fn dropnode node int = {
  var b = nodes[node].binding
  while b != 0 {
    let next = bindings[b].previous
    bindings[b] = Binding { previous = free.binding }
    free.binding = b + 1
    free.bindings = free.bindings + 1
    b = next
  }
  let slot = bucket nodes[node].view nodes[node].id
  if first[slot] == node + 1 then first[slot] = nodes[node].next else {
    var link = first[slot]
    while nodes[link - 1].next != node + 1 { link = nodes[link - 1].next }
    nodes[link - 1].next = nodes[node].next
  }
  nodes[node] = Node { binding = free.node }
  free.node = node + 1
  free.nodes = free.nodes + 1
}

fn byid id int -> int = byidin 0 id

fn byidin view int, id int -> int = {
  if id <= 0 then return -1
  var link = first[bucket view id]
  while link != 0 && (nodes[link - 1].id != id || nodes[link - 1].view != view) {
    link = nodes[link - 1].next
  }
  link - 1
}

-- Reaching the permanent root proves both the grant and node are live.
-- Retiring a subtree root hides the entire observed containment chain.
fn access scope int, node int -> std.fs.Status = {
  use std.fs
  var i = node
  var within = false
  while i >= 0 {
    if i == scope then within = true
    if nodes[i].id == 1 then return if within then fs.Ok else fs.Denied
    let b = ref bindings[nodes[i].binding]
    if b.retired != 0 then return fs.Missing
    i = b.parent
  }
  fs.Missing
}

fn live node int -> std.fs.Status = access node node
fn child parent int, name str -> int = childat parent name history.len

fn childat parent int, name str, generation int -> int = {
  var i = nodes[parent].child
  while i != 0 {
    let b = ref bindings[i]
    let order = resolver.names.compare b.name name
    if order > 0 then break
    if order == 0 && b.born <= generation && (b.retired == 0 || generation < b.retired) then return b.node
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

-- Do two generations list the same files by the same names? Both are in the
-- order of the names, whatever became of an entry in between.
fn listsame node int, a int, b int -> bool = {
  var i = visible nodes[node].child a
  var j = visible nodes[node].child b
  while i != 0 && j != 0 {
    if i != j && (bindings[i].node != bindings[j].node || !blobs.same bindings[i].name bindings[j].name) then return false
    i = visible bindings[i].sibling a
    j = visible bindings[j].sibling b
  }
  i == j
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

-- The archive carries one mount epoch and generation for an entire birth.
-- Keep the epoch intact and identify each grouped member in the high word.
-- All grouped tokens differ from the old unqualified publication token.
fn birthrevision epoch std.fs.Epoch, generation int, ordinal int -> std.fs.Token = {
  std.fs.Token { epoch, u64 (ordinal + 1) << 32 | u64 generation }
}

-- The permanent root predates generation one. Its initial revision
-- survives remount and cannot equal a publication or the wildcard.
fn versionat node int, generation int -> int = {
  var h = nodes[node].head
  while h != 0 && projection.versions[h - 1].generation > generation {
    h = projection.versions[h - 1].previous
  }
  h
}

fn infoat node int, generation int -> std.fs.FileInfo = {
  let h = versionat node generation
  if h != 0 then return projection.versions[h - 1].info
  var info = std.fs.FileInfo { filesystem = filesystem, file = nodes[node].id }
  info.revision.epoch = try decode std.fs.Epoch filesystem
  info.revision.serial = 18446744073709551615
  info
}

fn bind node int, parent int, name str, generation int = {
  var prev = 0
  var next = nodes[parent].child
  while next != 0 && resolver.names.compare bindings[next].name name < 0 {
    prev = next
    next = bindings[next].sibling
  }
  var b = Binding { node = node, parent = parent, born = generation, previous = nodes[node].binding, sibling = next }
  for c in name { push b.name c }
  let index = addbinding b
  nodes[node].binding = index
  if prev == 0 then nodes[parent].child = index else bindings[prev].sibling = index
}

-- parent == -1 denotes recursive deletion. The caller resolved all
-- destination prefixes from a live handle before supplying the final leaf.
fn bindingcheck scope int, node int, parent int, occupied int, mode int -> std.fs.Status = {
  use std.fs
  if node < 0 then return fs.Missing
  if nodes[node].id == 1 then return fs.Denied
  let binding = ref bindings[nodes[node].binding]
  if binding.retired != 0 then return fs.Missing
  let source = access scope binding.parent
  if source != fs.Ok then return source
  if parent < 0 then return fs.Ok
  let destination = access scope parent
  if destination != fs.Ok then return destination
  if let _ = (infoat parent history.len).alias then if visible nodes[parent].child history.len == 0 then return fs.Invalid
  if access node parent == fs.Ok then return fs.Cycle
  if occupied >= 0 && (mode == fs.EXCLUSIVE || occupied != node && visible nodes[occupied].child history.len != 0) then return fs.Occupied
  fs.Ok
}

fn sametarget a opt std.fs.FileRef, b opt std.fs.FileRef -> bool = {
  if let x = a then {
    if let y = b then return x.file == y.file && blobs.same x.filesystem y.filesystem
    return false
  }
  if let _ = b then return false
  true
}

-- Check both end points of a snapshot grant against their physical bindings
-- at that generation. Binding versions can be older than the node's parent.
fn accessat scope int, node int, gen int -> std.fs.Status = {
  use std.fs
  if gen == history.len then return access scope node
  var n = node
  var within = false
  while n >= 0 {
    if n == scope then within = true
    if nodes[n].id == 1 then return if within then fs.Ok else fs.Denied
    var b = nodes[n].binding
    while b != 0 && bindings[b].born > gen { b = bindings[b].previous }
    if b == 0 || bindings[b].retired != 0 && bindings[b].retired <= gen then return fs.Missing
    n = bindings[b].parent
  }
  fs.Missing
}

-- Each observed alias occupies one bit. Rechecking its assignment stamp
-- also catches a target changed away and back before a staged close.
const WORDS int = (NODES + 63) / 64

type Trace = arr WORDS u64

fn checktrace scope int, trace ref Trace, gen int -> std.fs.Status = {
  use std.fs
  for word in 0..WORDS {
    if trace[word] == 0 then continue
    for bit in 0..64 {
      if trace[word] & u64 1 << u64 bit == 0 then continue
      let node = word * 64 + bit
      let allowed = access scope node
      if allowed != fs.Ok then return allowed
      if nodes[node].aliasversion > gen then return fs.Conflict
      if visible nodes[node].child history.len != 0 then continue
      if let to = (infoat node history.len).alias then {
        if !blobs.same to.filesystem filesystem then return fs.Denied
        let target = byidin nodes[node].view to.file
        let access = access scope target
        if access != fs.Ok then return access
        if nodes[target].aliasversion > gen then return fs.Conflict
      }
    }
  }
  fs.Ok
}

-- An alias with physical children is dormant.
fn follow scope int, start int, gen int, trace ref Trace -> std.fs.Status, int = {
  use std.fs
  var node = start
  var seen = arr WORDS u64
  loop {
    let info = infoat node gen
    if let to = info.alias then {
      let word = node / 64
      let mask = u64 1 << u64 (node % 64)
      if seen[word] & mask != 0 then return fs.AliasLoop, -1
      seen[word] = seen[word] | mask
      trace[word] = trace[word] | mask
      if visible nodes[node].child gen != 0 then return fs.Ok, node
      if !blobs.same to.filesystem filesystem then return fs.Denied, -1
      node = byidin nodes[node].view to.file
      let allowed = accessat scope node gen
      if allowed == fs.Missing then return fs.DanglingAlias, -1
      if allowed != fs.Ok then return allowed, -1
    } else return fs.Ok, node
  }
  return fs.AliasLoop, -1
}

-- Resolve only prefixes here. The final named entry can be moved, deleted,
-- copied or detached even when its immediate alias does not resolve.
fn walk scope int, base int, path str, trace ref Trace -> std.fs.Status, int, int, int = walkat scope base path history.len trace

fn walkat scope int, base int, path str, generation int, trace ref Trace -> std.fs.Status, int, int, int = {
  var parent = base
  var start = 0
  loop {
    let end = endof path start
    let node = childat parent path[start..end] generation
    if node < 0 || end == path.len then return std.fs.Ok, parent, node, start
    let status, target = follow scope node generation trace
    if status != std.fs.Ok then return status, -1, -1, 0
    parent = target
    start = end + 1
  }
  return std.fs.Invalid, -1, -1, 0
}

fn emptytrace -> Trace = arr WORDS u64

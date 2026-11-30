-- A node has a stable slot and ID. A binding keeps its name and parent for
-- its whole lifetime, including after retirement. Sorted sibling chains
-- contain all versions so a list cursor can finish at its pinned generation.
const NODES int = 4096

type Node = rec
  id int,
  binding int,
  born int,
  copybirth int,
  head int,
  content int,
  aliasversion int,
  child int

type Binding = rec
  node int,
  parent int,
  name buffer 255 byte,
  born int,
  retired int,
  previous int,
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
  use std.fs
  var i = node
  var within = false
  while i >= 0 {
    if i == scope then within = true
    if i == 0 then return if within then fs.Ok else fs.Denied
    let b = ref bindings[nodes[i].binding]
    if b.retired != 0 then return fs.Missing
    i = b.parent
  }
  fs.Missing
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

-- The archive carries one mount epoch and generation for an entire birth.
-- Keep the epoch intact and identify each grouped member in the high word.
-- All grouped tokens differ from the old unqualified publication token.
fn birthrevision epoch std.fs.Epoch, generation int, ordinal int -> std.fs.Token = {
  std.fs.Token { epoch, u64 (ordinal + 1) << 32 | u64 generation }
}

-- The permanent root predates generation one. Its initial revision
-- survives remount and cannot equal a publication or the wildcard.
fn infoat node int, generation int -> std.fs.FileInfo = {
  let n = ref nodes[node]
  var head = n.head
  while head > generation { head = history[head - 1].previous }
  if head != 0 then return history[head - 1].info
  if n.copybirth != 0 then return copies.births[n.copybirth - 1]
  var info = std.fs.FileInfo { filesystem = filesystem, file = n.id }
  if n.born != 0 then {
    let leaf = ref history[n.born - 1].info
    info.revision = birthrevision leaf.revision.epoch n.born (leaf.file - n.id)
  } else {
    info.revision.epoch = try decode std.fs.Epoch filesystem
    info.revision.serial = 18446744073709551615
  }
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
  var b = Binding { node = node, parent = parent, born = history.len + 1, previous = nodes[node].binding, sibling = next }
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
    if id != first then saved.info.revision = birthrevision saved.info.revision.epoch (history.len + 1) 0
    if id >= nextid && first <= lastid then nextid = (if id < lastid then id else lastid) + 1
  }
  update node saved
}

fn update node int, saved ref Saved = {
  var prior = std.fs.FileInfo { }.alias
  if nodes[node].born != history.len + 1 then prior = (infoat node history.len).alias
  if !sametarget prior saved.info.alias then nodes[node].aliasversion = history.len + 1
  saved.previous = nodes[node].head
  nodes[node].content = history.len + 1
  nodes[node].head = history.len + 1
  push history (copy saved)
  backlinks.refresh node
}

-- parent == -1 denotes recursive deletion. The caller resolved all
-- destination prefixes from a live handle before supplying the final leaf.
fn bindingcheck scope int, node int, parent int, occupied int, mode int -> std.fs.Status = {
  use std.fs
  if node < 0 then return fs.Missing
  if node == 0 then return fs.Denied
  let binding = ref bindings[nodes[node].binding]
  if binding.retired != 0 then return fs.Missing
  let source = access scope binding.parent
  if source != fs.Ok then return source
  if parent < 0 then return fs.Ok
  let destination = access scope parent
  if destination != fs.Ok then return destination
  if let to = (infoat parent history.len).alias then if visible nodes[parent].child history.len == 0 then return fs.Invalid
  if access node parent == fs.Ok then return fs.Cycle
  if occupied >= 0 && (mode == fs.EXCLUSIVE || occupied != node && visible nodes[occupied].child history.len != 0) then return fs.Occupied
  fs.Ok
}

fn mutate saved ref Saved, stamp std.fs.Token, node int, parent int, name str, occupied int = {
  saved.info = infoat node history.len
  let oldparent = bindings[nodes[node].binding].parent
  if parent < 0 then {
    backlinks.forget node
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
  if parent < 0 || occupied != node then {
    if let dormant = (infoat oldparent history.len).alias then {
      if visible nodes[oldparent].child history.len == 0 then nodes[oldparent].aliasversion = history.len
    }
    backlinks.refresh oldparent
    if parent >= 0 then backlinks.refresh parent
    if occupied >= 0 then backlinks.refresh occupied
  }
}

fn sametarget a opt std.fs.FileRef, b opt std.fs.FileRef -> bool = {
  if let x = a then {
    if let y = b then return x.file == y.file && blobs.same x.filesystem y.filesystem
    return false
  }
  if let y = b then return false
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
    if n == 0 then return if within then fs.Ok else fs.Denied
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
        let target = byid to.file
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
      node = byid to.file
      let allowed = accessat scope node gen
      if allowed == fs.Missing then return fs.DanglingAlias, -1
      if allowed != fs.Ok then return allowed, -1
    } else return fs.Ok, node
  }
  return fs.AliasLoop, -1
}

-- Resolve only prefixes here. The final named entry can be moved, deleted,
-- copied or detached even when its immediate alias does not resolve.
fn walk scope int, base int, path str, trace ref Trace -> std.fs.Status, int, int, int = {
  var parent = base
  var start = 0
  loop {
    let end = endof path start
    let node = child parent path[start..end]
    if node < 0 || end == path.len then return std.fs.Ok, parent, node, start
    let status, target = follow scope node history.len trace
    if status != std.fs.Ok then return status, -1, -1, 0
    parent = target
    start = end + 1
  }
  return std.fs.Invalid, -1, -1, 0
}

fn emptytrace -> Trace = arr WORDS u64

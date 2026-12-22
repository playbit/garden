type Seen = rec
  callee u32,
  parameter u32,
  child u32,
  next u32,
  origin u32,
  elements u32,
  previous u32

-- The same tuple can contain a repeated local or several different
-- locals of its type. The input positions are only for this walk.
-- Intern each list from the tail, after its children, so both tuples
-- get the same key. Only roots carry a parameter number.
type Part = rec
  child u32,
  next u32,
  origin u32,
  elements u32,
  parent int,
  key u32

-- An unfinished edge back to an active input terminates a cycle.
fn remember s ref snapshot.Snapshot, seen ref buffer Seen, arg bind.Argument, parts ref buffer Part -> bool = {
  let before = u32 seen.len
  let member = int arg.callee - 1
  var i = 0
  loop {
    let part = parts[i]
    parts[i].key = 0xffffffff
    let child = if part.child == 0 then u32 0 else parts[int part.child].key
    let next = if part.next == 0 then u32 0 else parts[int part.next].key
    if part.child != 0 && child == 0 || part.next != 0 && next == 0 then {
      let target = if part.child != 0 && child == 0 then part.child else part.next
      parts[int target].parent = i
      i = int target
      continue
    }
    let parameter = if i == 0 then arg.parameter else u32 0
    let head = s.definitions[member].mark
    var key = head
    while key != 0 {
      let old = seen[int key - 1]
      if old.parameter == parameter && old.child == child && old.next == next && old.origin == part.origin && old.elements == part.elements then break
      key = old.previous
    }
    if key == 0 then {
      push seen Seen { arg.callee, parameter, child, next, part.origin, part.elements, head }
      key = u32 seen.len
      s.definitions[member].mark = key
    }
    if i == 0 then return key > before
    parts[i].key = key
    i = part.parent
  }
}

-- Decide replay once for the whole argument. A changing input
-- can reach different result positions at two sites in one caller.
-- Only a nominal type can distinguish a later field projection.
-- An unknown leaf cannot select a printer by its syntax position.
fn observe s ref snapshot.Snapshot, b ref bind.Bindings, p ref parse.Parser, r ref resolve.Scope, input ref parse.Input, args slice bind.Argument, arg bind.Argument, chain slice resolve.Cursor, seen ref buffer Seen, paths ref buffer u32 -> bool = {
  var inputs = buffer resolve.Input
  trim paths
  var levels = 0
  var parts = buffer Part
  var node = arg
  var depth = chain.len
  var i = 0
  loop {
    let kind = resolve.value_kind r b s p input node args chain[0..depth] true levels
    let first = if r.whole == 0 then u32 0 else resolve.expand r p inputs paths
    let next = if i != 0 && p.nodes[int inputs[i - 1].node].next != 0 then u32 (i + 1) else u32 0
    let origin = if kind == types.Invalid then r.nominal else 0x80000000 | u32 (byte kind)
    push parts Part { child = first, next = next, origin = origin, elements = r.elements }
    if i == inputs.len then return remember s seen arg parts
    node = resolve.resume r inputs[i] paths[0..paths.len]
    levels = inputs[i].count
    depth = inputs[i].depth
    i = i + 1
  }
}

-- Follow a concrete argument through forwarded calls only when
-- its caller is active. Keep intermediate projections on the path.
-- A recursive call to the same parameter closes that path.
-- A diamond of unchanged arguments reaches the same parameter
-- once. A projection starts a new value for its descendants.
fn printers s ref snapshot.Snapshot, b ref bind.Bindings, p ref parse.Parser, r ref resolve.Scope, input ref parse.Input, args slice bind.Argument, first int, seen ref buffer Seen, paths ref buffer u32, chain ref buffer resolve.Cursor, queue ref buffer u32 = {
  trim chain
  push chain resolve.Cursor { u32 first, u32 (first + 1), s.definitions[int args[first].callee - 1].first_arg }
  var depth = 1
  while depth != 0 {
    let frame = chain[depth - 1]
    let current = args[int frame.first]
    if frame.next == s.definitions[int current.callee - 1].end_arg then {
      depth = depth - 1
      continue
    }
    chain[depth - 1].next = frame.next + 1
    let use_arg = args[int frame.next]
    if use_arg.sources & u64 1 << u64 current.parameter == 0 then continue
    if use_arg.callee != 0 then {
      var cycle = false
      for j in 0..depth {
        let prior = args[int chain[j].first]
        if prior.callee == use_arg.callee && prior.parameter == use_arg.parameter then cycle = true
      }
      if cycle then continue
      let i = int use_arg.callee - 1
      if !observe s b p r input args use_arg chain[0..depth] seen paths then continue
      let next = s.definitions[i].first_arg
      let more = resolve.Cursor { frame.next, frame.next + 1, next }
      if depth == chain.len then push chain more else chain[depth] = more
      depth = depth + 1
      continue
    }
    let name = resolve.printer (resolve.value_kind r b s p input use_arg args chain[0..depth] false 0)
    if name.len == 0 then continue
    let member = (bind.lookup b s input name).owner
    if member == 0 then continue
    let target = s.definitions[int member - 1]
    if target.deferred && target.roles & (resolve.CALLED | resolve.LIVE) == resolve.LIVE then push queue (member - 1)
    s.definitions[int member - 1].roles = target.roles | resolve.CALLED
  }
  for entry in seen { s.definitions[int entry.callee - 1].mark = 0 }
  trim seen
  trim paths
}

-- The first walk includes child programs in the order their names
-- occur. The executable walk stops at each prog operand. A child's
-- edges matter there only when an ordinary call reaches it too.
-- A generic or block-taking function can be reached implicitly
-- without a checked body. Its names are live, but calls and binary
-- pins in it take effect only when an instance is needed.
-- An inner prog can trigger a separate executable walk. That
-- walk skips the whole outer operand, including the inner pin.
fn walk s ref snapshot.Snapshot, b ref bind.Bindings, p ref parse.Parser, r ref resolve.Scope, input ref parse.Input, args slice bind.Argument, separate bool, queue ref buffer u32 -> bool = {
  var chain = buffer resolve.Cursor
  var seen = buffer Seen
  var paths = buffer u32
  var named = false
  for i in 0..s.definitions.len {
    s.definitions[i].roles = 0
    s.definitions[i].mark = 0
  }
  if r.all_text then {
    for i in 0..s.definitions.len {
      if s.standalone && s.definitions[i].text != 0 then break
      let n = p.nodes[int s.definitions[i].node]
      if n.kind == parse.Function && n.c == 0 then continue
      s.definitions[i].roles = resolve.LIVE
      push queue (u32 i)
    }
  } else {
    s.definitions[s.root].roles = resolve.LIVE
    push queue (u32 s.root)
  }
  if s.standalone && !r.collect then {
    for i in 0..s.definitions.len {
      let n = p.nodes[int s.definitions[i].node]
      if n.kind == parse.Global && n.b != 0 then {
        s.definitions[i].roles = resolve.LIVE
        push queue (u32 i)
      }
    }
  }
  var next = 0
  while next < queue.len {
    let d = s.definitions[int queue[next]]
    next = next + 1
    let active = !d.deferred || d.roles & resolve.CALLED != 0
    if active then {
      if d.projection_limit then {
        r.exhausted = true
        return false
      }
      for i in int d.first_arg..int d.end_arg {
        let arg = args[i]
        if arg.sources & 1 == 0 then continue
        printers s b p r input args i seen paths chain queue
      }
    }
    for i in 0..d.count {
      let slot = b.edges[int d.edge + i]
      let offset = if separate then slot.ordinary else slot.written
      let e = b.edges[int d.edge + int offset]
      let old = s.definitions[int e.target].roles
      var roles = if active then e.roles else e.roles & (resolve.LIVE | resolve.PROGRAM)
      if e.roles & (resolve.CONDITIONAL | resolve.NESTED_PROGRAM) != 0 then {
        if e.roles & resolve.NESTED_PROGRAM != 0 && p.nodes[int s.definitions[int e.target].node].kind == parse.Function then named = true
        if !separate then roles = roles | resolve.LIVE
      }
      if roles & resolve.PROGRAM != 0 then {
        let target = p.nodes[int s.definitions[int e.target].node]
        if target.kind == parse.Function then {
          named = true
          if !separate then roles = roles | resolve.LIVE
        } else if !active then {
          roles = if separate then roles & resolve.LIVE else resolve.LIVE
        }
      }
      let added = (old | roles) ^ old
      if added & resolve.LIVE != 0 || added & resolve.CALLED != 0 && s.definitions[int e.target].deferred then push queue e.target
      s.definitions[int e.target].roles = old | roles
    }
  }
  return named
}

-- An unchecked prog operand that is not a function has only an
-- ordinary source edge. When a named child requires a separate
-- executable walk, prog never contributes an ordinary edge.
-- C folds each syntax site once before separating child programs.
-- Each source digest occupies four of the 65536 constant words.
fn mark s ref snapshot.Snapshot, b ref bind.Bindings, p ref parse.Parser, r ref resolve.Scope, input ref parse.Input, args slice bind.Argument, queue ref buffer u32, executable ref buffer u32 -> str = {
  let separate = walk s b p r input args false queue
  if r.exhausted then return "too many printer projections"
  var sources = u32 0
  var fields = 0
  for d in s.definitions {
    if d.roles & resolve.LIVE == 0 then continue
    let decl = p.nodes[int d.node]
    if d.unresolved then {
      if decl.kind != parse.Function || decl.c == 0 || d.unresolved_signature || !d.deferred || d.roles & resolve.CALLED != 0 then return "unresolved source name"
    }
    sources = sources + d.sources
    if decl.kind != parse.Constant then continue
    let ty = p.nodes[int decl.a]
    if ty.kind != parse.NamedType then continue
    let token = r.refs[int ty.token]
    if token == 0 || token >= 0x80000000 then continue
    let owner = types.member s.definitions[0..s.definitions.len] (token - 1)
    let def = p.nodes[int s.definitions[owner].node]
    if def.kind != parse.Type then continue
    let rec_type = p.nodes[int def.a]
    if rec_type.kind != parse.Record then continue
    var id = rec_type.a
    while id != 0 {
      fields = fields + 1
      if fields > 65536 then return "too many record constant fields"
      id = p.nodes[int id].next
    }
  }
  if sources > 16384 then return "sourceof exceeds shared constant field space"
  if fields > 65536 - 4 * int sources then return "too many slots for record constants and sourceof"
  if separate then {
    if r.with_children then {
      let _ = walk s b p r input args true executable
    } else {
      trim queue
      let _ = walk s b p r input args true queue
    }
  }
  if r.exhausted then return "too many printer projections"
  let mask = resolve.LIVE | resolve.PROGRAM | resolve.BINARY | (if r.collect then resolve.CALLED else 0)
  for i in 0..s.definitions.len { s.definitions[i].roles = s.definitions[i].roles & mask }
  ""
}

type Manifest = rec assets buffer 60 arr 32 byte, pins buffer arr 32 byte

fn asset m ref Manifest, digest arr 32 byte -> bool = {
  var at_slot = 0
  while at_slot < m.assets.len {
    let order = hash.compare m.assets[at_slot] digest
    if order == 0 then return true
    if order > 0 then break
    at_slot = at_slot + 1
  }
  if m.assets.len == 60 then return false
  var end = m.assets.len
  push m.assets digest
  while end > at_slot {
    m.assets[end] = m.assets[end - 1]
    end = end - 1
  }
  m.assets[at_slot] = digest
  true
}

fn pin text str -> opt arr 32 byte = {
  if text.len != 66 then return None
  var id = arr 32 byte
  var bits = byte 0
  for i in 0..64 {
    let c = text[i + 1]
    var digit = byte 0
    if c >= 48 && c <= 57 then digit = c - 48 else if c >= 97 && c <= 102 then digit = c - 87 else return None
    id[i / 2] = id[i / 2] * 16 + digit
    bits = bits | digit
  }
  if bits == 0 then return None
  id
}

-- Distinct blobs share a slot only when their full digests match.
-- Keep one binary pin per named constant until code hashes are known.
-- sourceof consumes four of the 65536 shared constant words per
-- syntax site, once even when the body has several instances.
fn read m ref Manifest, s ref types.Source, typed bool -> str = {
  for d in s.definitions {
    if d.roles == 0 then continue
    let decl = s.nodes[int d.node]
    if !typed && d.roles & resolve.PROGRAM != 0 && (decl.kind != parse.Function || decl.c == 0) then return "prog needs a function"
    if !typed && d.roles & resolve.BINARY != 0 && decl.kind != parse.Constant then return "binary needs a constant"
    if decl.kind != parse.Constant then continue
    let expr = s.nodes[int decl.b]
    if expr.kind == parse.Blob then {
      let text = types.spelling s expr
      let digest = try std.base58.decode32 text[1..text.len - 1]
      if !asset m digest then return "more than 60 assets"
    }
    if !typed && d.roles & resolve.BINARY != 0 then {
      if expr.kind != parse.String then return "expected a binary digest"
      if let digest = pin (types.spelling s expr) then push m.pins digest else return "invalid binary digest"
    }
  }
  ""
}

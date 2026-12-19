type Seen = rec
  callee u32,
  parameter u32,
  origin u32,
  start u32,
  count u32,
  previous u32

-- Sibling fields can pass the same type arguments on different
-- paths. A new syntax site for each copy would double the work at
-- every forwarding layer. Compare resolved type syntax in lockstep.
-- At most two siblings wait at each of the 64 parser levels.
fn same_site p ref parse.Parser, input ref parse.Input, r ref resolve.Scope, left u32, right u32 -> bool = {
  if left == right then return true
  let x = p.nodes[int left]
  let y = p.nodes[int right]
  if x.kind != parse.NamedType || y.kind != parse.NamedType then return false
  if r.refs[int x.token] == 0 || r.refs[int x.token] != r.refs[int y.token] then return false
  var lhs = arr 129 u32
  var rhs = arr 129 u32
  lhs[0] = x.b
  rhs[0] = y.b
  var top = 1
  while top != 0 {
    top = top - 1
    let a = lhs[top]
    let b = rhs[top]
    if a == b then continue
    if a == 0 || b == 0 then return false
    let u = p.nodes[int a]
    let v = p.nodes[int b]
    if u.kind != v.kind || r.refs[int u.token] != r.refs[int v.token] then return false
    if !lex.same (parse.spelling input (int u.token)) (parse.spelling input (int v.token)) then return false
    if top + 3 > lhs.len then return false
    lhs[top] = u.next
    rhs[top] = v.next
    lhs[top + 1] = u.b
    rhs[top + 1] = v.b
    lhs[top + 2] = u.a
    rhs[top + 2] = v.a
    top = top + 3
  }
  true
}

-- Two projections may reach the same field declaration through
-- different type arguments. Compare the full path for aggregates.
-- Scalars of a given kind always select the same printer.
fn remember s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, seen ref buffer Seen, paths ref buffer u32, arg bind.Argument, r ref resolve.Scope, kind types.Kind -> bool = {
  var key = r.origin
  var count = r.levels
  if kind != types.Invalid && byte kind <= byte types.Cell then {
    key = 0x80000000 | u32 (byte kind)
    count = 0
  }
  let i = int arg.callee - 1
  let head = s.definitions[i].mark
  var old = head
  while old != 0 {
    let entry = seen[int old - 1]
    old = entry.previous
    if entry.parameter != arg.parameter || entry.origin != key || int entry.count != count then continue
    var j = 0
    while j < count && same_site p input r paths[int entry.start + j] r.applications[j] {
      j = j + 1
    }
    if j == count then return false
  }
  push seen Seen { arg.callee, arg.parameter, key, u32 paths.len, u32 count, head }
  for j in 0..count { push paths r.applications[j] }
  s.definitions[i].mark = u32 seen.len
  true
}

-- Follow a concrete argument through forwarded calls only when
-- its caller is active. Keep intermediate projections on the path.
-- A recursive call to the same parameter closes that path.
-- A diamond of unchanged arguments reaches the same parameter
-- once. A projection starts a new value for its descendants.
fn printers s ref snapshot.Snapshot, b ref bind.Bindings, p ref parse.Parser, r ref resolve.Scope, input ref parse.Input, args slice bind.Argument, first bind.Argument, seen ref buffer Seen, paths ref buffer u32, chain ref buffer resolve.Cursor, queue ref buffer u32 = {
  trim chain
  push chain resolve.Cursor { first.value, first.callee, first.parameter, s.definitions[int first.callee - 1].first_arg }
  var depth = 1
  while depth != 0 {
    let frame = chain[depth - 1]
    if frame.next == s.definitions[int frame.callee - 1].end_arg then {
      depth = depth - 1
      continue
    }
    chain[depth - 1].next = frame.next + 1
    let use_arg = args[int frame.next]
    if use_arg.source != frame.parameter then continue
    if use_arg.callee != 0 then {
      var cycle = false
      for j in 0..depth {
        if chain[j].callee == use_arg.callee && chain[j].parameter == use_arg.parameter then cycle = true
      }
      if cycle then continue
      let i = int use_arg.callee - 1
      let kind = resolve.value_kind r b s p input use_arg.value chain[0..depth]
      if !remember s p input seen paths use_arg r kind then continue
      let next = s.definitions[i].first_arg
      let more = resolve.Cursor { use_arg.value, use_arg.callee, use_arg.parameter, next }
      if depth == chain.len then push chain more else chain[depth] = more
      depth = depth + 1
      continue
    }
    let name = resolve.printer (resolve.value_kind r b s p input use_arg.value chain[0..depth])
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
  s.definitions[s.root].roles = resolve.LIVE
  push queue (u32 s.root)
  var next = 0
  while next < queue.len {
    let d = s.definitions[int queue[next]]
    next = next + 1
    let active = !d.deferred || d.roles & resolve.CALLED != 0
    if active then {
      for i in int d.first_arg..int d.end_arg {
        let arg = args[i]
        if arg.source != 0 then continue
        printers s b p r input args arg seen paths chain queue
      }
    }
    for i in 0..d.count {
      let offset = b.edges[int d.edge + i].written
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
  var sources = u32 0
  var fields = 0
  for d in s.definitions {
    if d.roles & resolve.LIVE == 0 then continue
    sources = sources + d.sources
    let decl = p.nodes[int d.node]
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
  for i in 0..s.definitions.len {
    s.definitions[i].roles = s.definitions[i].roles & (resolve.LIVE | resolve.PROGRAM | resolve.BINARY)
  }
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

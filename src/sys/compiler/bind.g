-- A definition is a nominal identity. Two records with the same fields
-- can have different names, or the same name in two different snapshots.
-- Within each member, target follows the stored name order.
-- Map first uses back to those offsets, with and without
-- named children. A program operand can precede an ordinary
-- call of the same function. Each order and the source index
-- fit in the snapshot limit of 65535 definitions.
type Edge = rec
  target u32,
  previous u32,
  source u16,
  written u16,
  ordinary u16,
  roles byte

-- One site per completed call, in evaluation order. A generic
-- printer takes its target from the projected expression instead.
type Call = rec
  target u32,
  after u32,
  first u32,
  end u32,
  expression u32,
  program bool

-- A variant has its own declaration token, but references reach
-- its owning type when computing source identity.
type Symbol = rec owner u32, token u32

-- Generic arguments can forward a parameter through a projection.
-- A zero callee denotes a print. Bit zero marks a concrete input,
-- bits 1 through 32 the caller parameters supplying this value.
type Argument = rec
  callee u32,
  parameter u32,
  value u32,
  application u32,
  site u32,
  sources u64

type Bindings = rec
  table cap Memory,
  slots view Symbol in table,
  owners opt ref buffer u32,
  edges buffer Edge

fn create count int -> Bindings = {
  let table = try memcreate ((count * 16 + 4095) / 4096 * 4096)
  let slots = try map Symbol table
  Bindings { table = table, slots = slots }
}

-- Slot values and reverse links are one-based. Definition indices,
-- including the root, are zero-based as in the reader.
fn slot b ref Bindings, s ref snapshot.Snapshot, input ref parse.Input, name str -> int = {
  let hash = sha256 name
  var i = int (load u32 hash 0) % b.slots.len
  for _ in 0..b.slots.len {
    let sym = b.slots[i]
    if sym.owner == 0 then return i
    let ns = s.spaces[s.definitions[int sym.owner - 1].ns]
    let word = parse.spelling input (int sym.token)
    let n = ns.end - ns.start
    if name.len == n + word.len && lex.same name[n..name.len] word && lex.same name[0..n] input.source[ns.start..ns.end] then return i
    i = (i + 1) % b.slots.len
  }
  panic "full source name table"
}

-- From a source directory, a name is missing once the file of its
-- namespace has been declared. Until then that namespace is wanted.
-- After one name is unknown the rest of a walk is a guess. It can read a
-- file too early but not refuse one.
fn lookup b ref Bindings, s ref snapshot.Snapshot, input ref parse.Input, name str -> Symbol = {
  let i = slot b s input name
  let sym = b.slots[i]
  if s.found.len == 0 then return sym
  var space = s.recent
  if sym.owner != 0 then space = s.definitions[int sym.owner - 1].ns else {
    let data = input.source
    let prefix = name[0..snapshot.above name]
    let ns = s.spaces[space]
    let n = if ns.end == 0 then 0 else ns.end - ns.start - 1
    if space == 0 || n != prefix.len || !lex.same data[ns.start..ns.start + n] prefix then space = snapshot.consult s data prefix
    if space == 0 then return sym
    s.recent = space
  }
  let flags = s.spaces[space].flags
  if flags & (snapshot.WAITING | snapshot.REFUSED) == 0 then return sym
  if flags & snapshot.WAITING != 0 || s.need == 0 then snapshot.want s space snapshot.READ
  Symbol { }
}

-- Nullary system calls with an integer representation. monotime
-- additionally carries the prelude's point type when declared.
fn integer_query word str -> bool = {
  lex.same word "monotime" || lex.same word "walltime" || lex.same word "nop" || lex.same word "cpuTicks" || lex.same word "cpuHz"
}

fn record_call word str -> bool = {
  if word.len < 6 || !lex.same word[0..6] "record" then return false
  if lex.same word "recordmount" || lex.same word "recordstage" || lex.same word "recordedit" || lex.same word "recordeditread" || lex.same word "recordadopt" || lex.same word "recordwrite" || lex.same word "recordread" then return true
  lex.same word "recordhash" || lex.same word "recordhashstep" || lex.same word "recordfinish" || lex.same word "recordpublish" || lex.same word "recordretry" || lex.same word "recorddrop" || lex.same word "recordgrant" || lex.same word "recordmap"
}

-- A root system declaration is separate from ordinary name lookup.
const BUILTINS str = "write exit monotime walltime randombytes nop cpuTicks cpuHz memcreate memsize memread memwrite map sendraw encode store yield recordmount recordstage recordedit recordeditread recordadopt recordwrite recordread recordhash recordhashstep recordfinish recordpublish recorddrop recordretry recordgrant recordmap sha256 send recv"

fn declarable word str -> bool = {
  var i = 0
  while i < BUILTINS.len {
    let first = i
    while i < BUILTINS.len && BUILTINS[i] != 32 { i = i + 1 }
    if lex.same word BUILTINS[first..i] then return true
    i = i + 1
  }
  false
}

fn identities b ref Bindings, s ref snapshot.Snapshot, input ref parse.Input, p ref parse.Parser -> str = {
  let data = input.source
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    let decl = p.nodes[int d.node]
    let word = parse.spelling input (int decl.token)
    if d.ns == 1 && decl.kind == parse.Function && decl.c == 0 && !declarable word then return "root function has no body"
    if decl.kind == parse.Type then {
      var params = buffer 8 byte
      var arg = decl.b
      while arg != 0 {
        if params.len == 8 then return "more than 8 type parameters"
        let letter = (parse.spelling input (int p.nodes[int arg].token))[0]
        for c in params { if letter == c then return "duplicate type parameter" }
        push params letter
        arg = p.nodes[int arg].next
      }
    }
    if lex.same word "it" || lex.same word "Some" || lex.same word "None" then return "reserved declaration name"
    let pos = slot b s input data[d.name..d.end]
    if b.slots[pos].owner != 0 then return "duplicate source declaration"
    b.slots[pos] = Symbol { u32 (i + 1), p.nodes[int d.node].token }
    let group = s.objects[d.group]
    if load u32 data (group.start + 1) == 1 then s.definitions[i].hash = group.hash else {
      var member = arr 37 byte
      member[0] = snapshot.MEMBER
      for j in 0..32 { member[1 + j] = group.hash[j] }
      store member 33 (u32 d.index)
      s.definitions[i].hash = sha256 member
    }
  }
  ""
}

fn edges b ref Bindings, s ref snapshot.Snapshot, input ref parse.Input -> str = {
  let data = input.source
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    var pos = d.first
    s.definitions[i].edge = u32 b.edges.len
    for _ in 0..d.count {
      let start = pos
      while data[pos] != 0 { pos = pos + 1 }
      let id = (lookup b s input data[start..pos]).owner
      if id == 0 then return "missing source declaration"
      let j = int id - 1
      let target = s.definitions[j]
      let hash = data[pos + 1..pos + 33]
      var previous = u32 0
      if d.group == target.group then {
        if !lex.same hash (arr 32 byte) then return "expected an internal source reference"
        previous = target.reverse
        s.definitions[j].reverse = u32 (b.edges.len + 1)
      } else if !lex.same hash target.hash then return "wrong source revision"
      push b.edges Edge { target = u32 j, previous = previous, source = u16 i }
      pos = pos + 33
    }
  }
  ""
}

-- A group must be exactly one strongly connected component. Start
-- at each group's first member. Every member must be reachable from
-- it and be able to reach it, following only in-group references.
fn connected b ref Bindings, s ref snapshot.Snapshot, reverse bool -> bool = {
  var queue = buffer u32
  for i in 0..s.definitions.len {
    let first = s.definitions[i].index == 0
    s.definitions[i].seen = first
    if first then push queue (u32 i)
  }
  var pos = 0
  while pos < queue.len {
    let d = s.definitions[int queue[pos]]
    if reverse then {
      var index = d.reverse
      while index != 0 {
        let edge = b.edges[int index - 1]
        if !s.definitions[int edge.source].seen then {
          s.definitions[int edge.source].seen = true
          push queue (u32 edge.source)
        }
        index = edge.previous
      }
    } else {
      for j in 0..d.count {
        let id = b.edges[int d.edge + j].target
        if s.definitions[int id].group == d.group && !s.definitions[int id].seen then {
          s.definitions[int id].seen = true
          push queue id
        }
      }
    }
    pos = pos + 1
  }
  queue.len == s.definitions.len
}

fn variants b ref Bindings, s ref snapshot.Snapshot, input ref parse.Input, p ref parse.Parser, first int, collision (fn int, str, bool -> bool) -> str = {
  for i in first..s.definitions.len {
    let d = s.definitions[i]
    let root = p.nodes[int d.node]
    if root.kind != parse.Type then continue
    let body = p.nodes[int root.a]
    if body.kind != parse.Enumeration then continue
    let ns = s.spaces[d.ns]
    var a = body.a
    while a != 0 {
      let v = p.nodes[int a]
      let word = parse.spelling input (int v.token)
      if lex.same word "Some" || lex.same word "None" then {
        if !collision i word true then return "reserved variant name"
        a = v.next
        continue
      }
      if word.len > 64 then {
        if !collision i word false then return "variant name too long"
        a = v.next
        continue
      }
      var name = buffer 584 byte
      for c in input.source[ns.start..ns.end] { push name c }
      for c in word { push name c }
      let pos = slot b s input name[0..name.len]
      if b.slots[pos].owner != 0 then {
        if !collision i word false then return "duplicate variant name"
      } else b.slots[pos] = Symbol { u32 (i + 1), v.token }
      a = v.next
    }
  }
  ""
}

fn read b ref Bindings, s ref snapshot.Snapshot, input ref parse.Input, p ref parse.Parser -> str = {
  let names_error = identities b s input p
  if names_error.len > 0 then return names_error
  for i in 2..s.space_count {
    let ns = s.spaces[i]
    if (lookup b s input input.source[ns.start..ns.end - 1]).owner != 0 then return "namespace collides with declaration"
  }
  let edge_error = edges b s input
  if edge_error.len > 0 then return edge_error
  if !connected b s false || !connected b s true then return "disconnected source group"
  variants b s input p 0 { _ _ _ => false }
}

-- The source records of a definition, from an immutable directory of G
-- files. A file is parsed and declared when a name may be in it, so a
-- program is prepared from the files it consults and the definitions it
-- reaches. Checking a whole tree is unit.check_unit's.

-- lang/mirror_format.h
const FRAME int = 8

-- lang/share.h
const CLOSURE_MAX int = 8 * 1024 * 1024

-- A record as the store keeps it, in data[start..end]. Its first byte is
-- its kind. A group owns members[first..stop]. A selector's first is its
-- group. seen is the last closure that took it.
type Object = rec
  start int,
  end int,
  first int,
  stop int,
  seen int,
  hash arr 32 byte

-- One definition. Edges are sorted by the targets' names. low becomes
-- DONE once its group is written, as in hash.compute. Objects are
-- one-based.
type Node = rec
  first int,
  stop int,
  index u32,
  low u32,
  cursor int,
  mark u32,
  text u32,
  object u32,
  bound bool,
  dirty bool,
  seed int

const DONE u32 = 0xffffffff

-- The text objects by hash. There is one for a definition at most.
type Texts = rec memory cap Memory, slots view u32 in memory

fn texts -> Texts = {
  let memory = try memcreate (4 * 128 * 1024)
  let slots = try map u32 memory
  Texts { memory = memory, slots = slots }
}

-- What the roots so far have cost. tries counts the walks of definitions.
type Counts = rec
  listed int,
  files int,
  bytes int,
  defined int,
  tries int,
  retries int

-- A refused file keeps its report for every root that consults it. full
-- says that a limit of the unit was met. A fresh tree may have the room,
-- and a careful one reads no file on a guess. stuck is the definition
-- whose types were being read when the first name was unknown.
-- Without frames the caller has the directory. A closure that needs more of
-- it returns 0 with wanted, the first of the namespaces to list or to give
-- the file of. Every later one is a guess.
type Tree = rec
  source str,
  framed bool,
  wanted int,
  guess bool,
  base str,
  unit ref lex.Unit,
  text ref buffer byte,
  owners view u32,
  names ref unit.Names,
  pending ref buffer u32,
  reports ref buffer byte,
  full bool,
  careful bool,
  stuck u32,
  variants int,
  seeding int,
  counts Counts,
  scope ref resolve.Scope,
  bindings ref bind.Bindings,
  snapshot ref snapshot.Snapshot,
  parser ref parse.Parser,
  types ref types.Table,
  work ref resolve.Work,
  output ref render.Output,
  stack ref render.Stack,
  nodes ref buffer Node,
  edges ref buffer u32,
  objects ref buffer Object,
  data ref buffer byte,
  members ref buffer u32,
  texts ref Texts,
  order ref buffer u32,
  count int,
  serial int,
  size int

-- word/word.g as the name of a namespace with a dot after it. A path
-- that is none names nothing, so no name can consult it.
fn namespace path str, text ref buffer byte -> bool = {
  var word = 0
  var depth = 1
  for i in 0..path.len - 1 {
    let c = path[i]
    push text (if c == 47 then byte 46 else c)
    if c == 47 || c == 46 then {
      if i == word || lex.same path[0..i] "prelude" then return false
      word = i + 1
      depth = depth + 1
      if depth > 9 || c == 46 && i + 2 != path.len then return false
    } else if i - word >= 64 || !lex.lower c && (i == word || !lex.digit c && c != 95) then return false
  }
  true
}

-- Check the frames and count the namespaces that their paths can name.
-- Returns 0 if they are malformed.
fn frames data str -> int = {
  var names = 0
  var pos = 0
  while pos < data.len {
    if data.len - pos < FRAME then return 0
    let path = pos + FRAME
    let size = int (load u32 data pos)
    let len = int (load u32 data (pos + 4))
    if size < 3 || size > 1024 || size > data.len - path || len > data.len - path - size then return 0
    pos = (path + size + len + 7) / 8 * 8
    if pos > data.len || !lex.same data[path + size - 2..path + size] ".g" then return 0
    for c in data[path..path + size] { if c == 47 || c == 46 then names = names + 1 }
  }
  names
}

-- Name every file and directory and read none. std/fs.g is std.fs and
-- prelude.g the root. This is what a listing of each directory gives.
fn index s ref snapshot.Snapshot, data str, text ref buffer byte -> bool = {
  s.spaces[1].depth = 1
  s.space_count = 2
  var pos = 0
  while pos < data.len {
    let path = pos + FRAME
    let stop = path + int (load u32 data pos)
    if !file s text pos data[path..stop] then return false
    pos = (stop + int (load u32 data (pos + 4)) + 7) / 8 * 8
  }
  true
}

fn file s ref snapshot.Snapshot, text ref buffer byte, frame int, path str -> bool = {
  if lex.same path "prelude.g" then {
    if s.spaces[1].flags != 0 then return false
    s.spaces[1].flags = snapshot.WAITING
    s.spaces[1].frame = frame
    return true
  }
  let start = text.len
  if !namespace path text then return true
  var parent = 1
  var depth = 0
  for i in start..text.len {
    if text[i] != 46 then continue
    depth = depth + 1
    let last = i + 1 == text.len
    var id = snapshot.find s text[0..text.len] text[start..i]
    if id == 0 then {
      id = s.space_count
      snapshot.enter s text[0..text.len] { start = start, end = i + 1, depth = depth, parent = parent, flags = snapshot.LISTED }
    }
    if !last then s.spaces[id].flags = s.spaces[id].flags & snapshot.WAITING else {
      if s.spaces[id].flags & snapshot.WAITING != 0 then return false
      s.spaces[id].flags = s.spaces[id].flags | snapshot.WAITING
      s.spaces[id].frame = frame
    }
    parent = id
  }
  true
}

-- List or read the namespaces that a walk wanted. False when the first is
-- refused, with the reason. Only that one is no guess. A careful tree
-- leaves the guesses, since each takes room from what the program needs.
fn supply t ref Tree, out ref buffer byte -> bool = {
  let s = t.snapshot
  let first = s.need
  t.wanted = first
  t.guess = false
  s.need = 0
  if s.spaces[first].flags & snapshot.REFUSED == 0 then {
    if !t.framed then return false
    while t.wanted != 0 {
      if listing t then listed t
      if reading t then {
        let path = s.spaces[t.wanted].frame + FRAME
        let stop = path + int (load u32 t.source (path - FRAME))
        give t t.source[path..stop] t.source[stop..stop + int (load u32 t.source (path - FRAME + 4))]
      }
      next t
    }
    return true
  }
  while t.wanted != 0 { next t }
  t.stuck = 0
  var i = s.spaces[first].report
  while t.reports[i] != 0 {
    push out t.reports[i]
    i = i + 1
  }
  false
}

-- Go on to the next wanted namespace, whether this one was supplied or not.
-- A guess that fails is no answer, so the caller passes over it. It is
-- wanted again if the program does need it.
fn next t ref Tree = {
  let ns = ref t.snapshot.spaces[t.wanted]
  ns.flags = ns.flags & (255 ^ (snapshot.LIST | snapshot.READ))
  t.wanted = ns.wanted
  t.guess = true
}

-- Give the file of the wanted namespace, by its path in the directory.
fn give t ref Tree, path str, body str = {
  let s = t.snapshot
  let id = t.wanted
  let report = t.reports.len
  declare t id path body
  s.spaces[id].flags = s.spaces[id].flags & (255 ^ snapshot.WAITING) | (if t.reports.len == report then snapshot.DECLARED else snapshot.REFUSED)
  s.spaces[id].report = report
  if t.reports.len != report then push t.reports 0
}

-- Whether the wanted namespace is to be listed. The caller enters what its
-- directory holds and says so, and then gives the file if that is wanted.
fn listing t ref Tree -> bool = t.snapshot.spaces[t.wanted].flags & snapshot.LIST != 0

fn reading t ref Tree -> bool = {
  let flags = t.snapshot.spaces[t.wanted].flags
  flags & snapshot.READ != 0 && flags & snapshot.WAITING != 0 && !(t.guess && t.careful)
}

fn listed t ref Tree = {
  let ns = ref t.snapshot.spaces[t.wanted]
  ns.flags = ns.flags | snapshot.LISTED
  t.counts.listed = t.counts.listed + 1
}

-- One entry of a listed directory by its path, which for a directory ends as
-- a file's does. What names no namespace is passed over, as no name can
-- consult it. False if there is no more room.
fn enter t ref Tree, path str, directory bool -> bool = {
  let s = t.snapshot
  if path.len < 3 || !lex.same path[path.len - 2..path.len] ".g" then return true
  var id = 1
  if directory || !lex.same path "prelude.g" then {
    let start = t.text.len
    if !namespace path t.text then return true
    let all = t.text[0..t.text.len]
    let word = all[start..all.len - 1]
    id = snapshot.find s all word
    if id == 0 then {
      if s.space_count == s.spaces.len then return false
      id = s.space_count
      let parent = snapshot.find s all word[0..snapshot.above word]
      snapshot.enter s all { start = start, end = all.len, depth = s.spaces[parent].depth + 1, parent = parent, flags = snapshot.LISTED }
    }
  }
  let ns = ref s.spaces[id]
  ns.flags = if directory then ns.flags & (snapshot.WAITING | snapshot.DECLARED | snapshot.REFUSED) else ns.flags | snapshot.WAITING
  true
}

-- Parse a file and declare its definitions after those of the files before
-- it. Every token, node and definition keeps its number. What a refused
-- file leaves is never looked up.
fn declare t ref Tree, id int, path str, body str = {
  let s = t.snapshot
  let u = t.unit
  let p = t.parser
  let ns = s.spaces[id]
  let start = t.text.len
  let token = u.tokens.len
  let node = p.nodes.len
  let first = s.definitions.len
  t.counts.files = t.counts.files + 1
  t.counts.bytes = t.counts.bytes + body.len
  parse.put t.text body
  let issue = lex.scan_at u body start
  if issue.len != 0 then {
    t.full = true
    parse.put t.reports issue
    push t.reports 10
    return
  }
  p.fault = parse.OK
  p.top = 0
  p.name = 0
  p.start = 0
  p.stmt = 0
  var name = buffer byte
  parse.put name t.base
  parse.put name path
  let report = t.reports.len
  var parsed = parse.Input { t.text[0..t.text.len], t.unit.tokens[0..t.unit.tokens.len] }
  let status = unit.file s parsed unit.File { ns.start, ns.end, 0, 0, start, token } t.counts.files false name[0..name.len] p t.text t.reports
  var named = parse.Input { t.text[0..t.text.len], t.unit.tokens[0..t.unit.tokens.len] }
  for i in first..s.definitions.len {
    s.definitions[i].ns = id
    push t.nodes Node { }
  }
  if p.fault == parse.Limit then t.full = true
  if status == 1 || t.reports.len != report then return
  for i in node..p.nodes.len {
    if p.nodes[i].kind == parse.Variant then t.variants = t.variants + 1
  }
  if status != 0 || s.definitions.len + t.variants > 65535 then {
    t.full = true
    parse.put t.reports "lang: too many definitions\n"
    return
  }
  let problem = unit.declarations t.bindings s p named true first t.reports
  parse.put t.reports problem
}

-- Name the files of a directory and give it to use. False when that or
-- the prelude is refused, with the reason.
fn directory data str, base str, out ref buffer byte, use_tree (fn ref Tree) -> bool = opened data true base out { tree =>
  use_tree tree
}

-- Give a directory to use that the caller has, and nothing of it is known.
fn unread base str, out ref buffer byte, use_tree (fn ref Tree) -> bool = opened "" false base out { tree =>
  use_tree tree
}

-- The namespaces of a directory whose size is not known.
const SPACES int = 16384

-- The walk notes what a builtin expects of its arguments in the types.
fn opened data str, framed bool, base str, out ref buffer byte, use_tree (fn ref Tree) -> bool = {
  let count = if framed then frames data else SPACES
  var s = snapshot.create (count + 2) (2 * count + 1)
  var u = lex.Unit { }
  var p = parse.Parser { }
  var text = buffer byte
  if count == 0 || !index s data text then {
    parse.put out "lang: malformed source directory\n"
    return false
  }
  let names = try memcreate (4 * lex.MAX)
  let owners = try map u32 names
  var b = bind.create 65536
  b.owners = Some owners[0..owners.len]
  var scope = resolve.create lex.MAX
  scope.collect = true
  var imports = buffer unit.Import
  var aliases = buffer unit.Import
  var issues = buffer unit.Issue
  var messages = buffer byte
  var quiet = unit.Names { preparing = true, imports = ref imports, aliases = ref aliases, issues = ref issues, messages = ref messages }
  var nodes = buffer Node
  var waiting = buffer u32
  var reports = buffer byte
  var edges = buffer u32
  var objects = buffer Object
  var bytes = buffer byte
  var members = buffer u32
  var order = buffer u32
  let storage = try memcreate 4096
  let values = try map fold.Entry storage
  var parents = buffer u32
  var projections = buffer routes.Field
  var operands = buffer instance.Operand
  var reads = buffer u32
  var uses = buffer instance.Use
  var loans = buffer instance.Loan
  var positions = buffer instance.LocalSlot
  var concrete = buffer placement.Concrete
  var layouts = buffer placement.Value
  var pending = buffer u32
  var stores = buffer instance.Store
  var table = types.Table { parents = ref parents, projections = ref projections, operands = ref operands, memory = storage, values = values, reads = ref reads, uses = ref uses, loans = ref loans, slots = ref positions, concrete = ref concrete, layouts = ref layouts, pending = ref pending, stores = ref stores }
  push table.items types.Type { }
  var known = texts ()
  var work = resolve.Work { }
  var output = render.Output { }
  var stack = render.Stack { }
  var tree = Tree { source = data, framed = framed, base = base, unit = ref u, text = ref text, owners = owners, names = ref quiet, pending = ref waiting, reports = ref reports, scope = ref scope, bindings = ref b, snapshot = ref s, parser = ref p, types = ref table, work = ref work, output = ref output, stack = ref stack, nodes = ref nodes, edges = ref edges, objects = ref objects, data = ref bytes, members = ref members, texts = ref known, order = ref order }
  if s.spaces[1].flags & snapshot.WAITING != 0 then {
    snapshot.want s 1 snapshot.READ
    let _ = supply tree out
    if s.spaces[1].flags & snapshot.REFUSED != 0 then {
      snapshot.want s 1 snapshot.READ
      return supply tree out
    }
  }
  use_tree tree
  true
}

-- Append the object at start to the records and return its number.
fn finish t ref Tree, start int, first int, stop int -> u32 = {
  push t.objects Object { start, t.data.len, first, stop, 0, sha256 t.data[start..t.data.len] }
  u32 t.objects.len
}

-- Two definitions can have the same text. Their object is one.
fn share t ref Tree, object str -> u32 = {
  let hash = sha256 object
  var i = int (load u32 hash 0) % t.texts.slots.len
  while t.texts.slots[i] != 0 {
    if lex.same t.objects[int t.texts.slots[i] - 1].hash hash then return t.texts.slots[i]
    i = (i + 1) % t.texts.slots.len
  }
  let start = t.data.len
  parse.put t.data object
  let id = finish t start 0 0
  t.texts.slots[i] = id
  id
}

fn name t ref Tree, i int -> str = {
  let d = t.snapshot.definitions[i]
  t.text[d.name..d.end]
}

fn before a str, b str -> bool = {
  for i in 0..a.len {
    if i == b.len then return false
    if a[i] != b[i] then return a[i] < b[i]
  }
  a.len < b.len
}

fn sort t ref Tree, items view u32 = {
  for i in 1..items.len {
    let item = items[i]
    var j = i
    while j > 0 && before (name t (int item)) (name t (int items[j - 1])) {
      items[j] = items[j - 1]
      j = j - 1
    }
    items[j] = item
  }
}

fn implied t ref Tree, source ref parse.Input, targets ref buffer u32, word str = {
  let sym = bind.lookup t.bindings t.snapshot source word
  if sym.owner != 0 then push targets (sym.owner - 1)
}

fn lines t ref Tree, first int, last int -> int = {
  var n = 0
  for i in int t.unit.tokens[first].offset..int t.unit.tokens[last].offset {
    if t.text[i] == 10 then n = n + 1
  }
  n
}

-- The first token of a definition, before its name.
fn head t ref Tree, i int -> int = {
  var start = t.snapshot.definitions[i].token - 1
  while t.unit.tokens[start].kind == lex.Comment { start = start - 1 }
  var before_start = start - 1
  while before_start >= 0 && t.unit.tokens[before_start].kind == lex.Comment {
    before_start = before_start - 1
  }
  if before_start < 0 then return start
  let kind = t.unit.tokens[before_start].kind
  if kind == lex.Raw || kind == lex.Lower then before_start else start
}

-- A definition has the comment lines directly above it, those inside it,
-- the one beside its end and the lines under that one that an empty line
-- or the file's end follows (lang/parse.c). A line beside the end of the
-- definition above is that one's. Any other comment is the file's.
fn comments t ref Tree, source ref render.Source, i int = {
  let start = head t i
  var first = start
  while first > 0 && t.unit.tokens[first - 1].kind == lex.Comment && lines t (first - 1) first == 1 {
    if first > 1 && t.unit.tokens[first - 2].kind == lex.Semi && lines t (first - 2) (first - 1) == 0 then break
    first = first - 1
  }
  var semi = start
  let d = t.snapshot.definitions[i]
  if i + 1 < t.nodes.len && t.snapshot.definitions[i + 1].text == d.text then semi = head t (i + 1) else {
    while t.unit.tokens[semi].kind != lex.End { semi = semi + 1 }
  }
  semi = semi - 1
  while t.unit.tokens[semi].kind == lex.Comment { semi = semi - 1 }
  for token in first..semi {
    if t.unit.tokens[token].kind == lex.Comment then render.comment t.output source (u32 token)
  }
  var next = semi + 1
  if t.unit.tokens[next].kind != lex.Comment || lines t semi next != 0 then return
  render.comment t.output source (u32 next)
  next = next + 1
  if t.unit.tokens[next].kind != lex.Comment || lines t semi next != 1 then return
  var end = next + 1
  while t.unit.tokens[end].kind == lex.Comment && lines t (end - 1) end == 1 { end = end + 1 }
  if t.unit.tokens[end].kind != lex.End && lines t (end - 1) end == 1 then return
  for token in next..end { render.comment t.output source (u32 token) }
}

-- The tokens of a definition up to the next one or the file's end, and
-- its nodes.
fn range t ref Tree, i int -> int, int = {
  let p = t.parser
  let d = t.snapshot.definitions[i]
  if i + 1 < t.nodes.len then {
    let next = t.snapshot.definitions[i + 1]
    if next.text == d.text then return next.token, int next.node
  }
  var end = d.token
  while t.unit.tokens[end].kind != lex.End { end = end + 1 }
  end, if i + 1 == t.nodes.len then p.nodes.len else int t.snapshot.definitions[i + 1].node
}

-- Whether a name in a type is one of its own parameters.
fn parameter p ref parse.Parser, source ref parse.Input, decl parse.Node, n parse.Node -> bool = {
  if n.a != 0 || source.tokens[int n.token - 1].kind == lex.Full then return false
  var id = decl.b
  while id != 0 {
    let own = p.nodes[int id]
    if lex.same (parse.spelling source (int own.token)) (parse.spelling source (int n.token)) then return true
    id = own.next
  }
  false
}

-- A walk reads the types in the signature of each definition it refers to,
-- and through those the types they name. Bind them first. Names in a body
-- wait for its own walk, which knows its use directives. A definition is
-- seeded for good once nothing is unknown, and until then once in each
-- attempt.
-- An earlier attempt may have left a guess here.
fn seed t ref Tree, owner u32 = {
  let root = int owner - 1
  if t.nodes[root].seed < 0 || t.nodes[root].seed == t.seeding then return
  let certain = t.snapshot.need == 0
  let r = t.scope
  let p = t.parser
  let current = r.current
  let count = r.count
  let imports = r.imports
  r.count = 0
  r.imports = 0
  t.nodes[root].seed = t.seeding
  var source = parse.Input { t.text[0..t.text.len], t.unit.tokens[0..t.unit.tokens.len] }
  var top = 1
  if t.pending.len == 0 then push t.pending (u32 root) else t.pending[0] = u32 root
  var next = 0
  while next < top {
    let i = int t.pending[next]
    next = next + 1
    let d = t.snapshot.definitions[i]
    let first = p.nodes[int d.node]
    let end, stop = range t i
    var limit = end
    if first.kind != parse.Type then {
      limit = d.token
      while limit < end && t.unit.tokens[limit].kind != lex.Equal { limit = limit + 1 }
    }
    r.current = u32 (i + 1)
    var kind = 0
    for id in int d.node..stop {
      let n = p.nodes[id]
      if n.kind == parse.Constructor && lex.same (parse.spelling source (int n.token)) "cap" then kind = int n.a
      if n.kind != parse.NamedType || int n.token >= limit then continue
      if id == kind && n.a == 0 && t.unit.tokens[int n.token - 1].kind != lex.Full then continue
      if first.kind == parse.Type && parameter p source first n then continue
      r.refs[int n.token] = 0
      t.owners[int n.token] = 0
      t.names.owner = 0
      unit.reference t.names r t.bindings t.snapshot t.parser source n resolve.Visit false
      if t.names.owner == 0 then continue
      let target = int t.names.owner - 1
      if t.nodes[target].seed < 0 || t.nodes[target].seed == t.seeding then continue
      t.nodes[target].seed = t.seeding
      if top == t.pending.len then push t.pending (u32 target) else t.pending[top] = u32 target
      top = top + 1
    }
  }
  r.current = current
  r.count = count
  r.imports = imports
  if t.snapshot.need == 0 then {
    for i in 0..top { t.nodes[int t.pending[i]].seed = -1 }
  } else if certain then t.stuck = owner
}

-- A chain of types shows one file at a time. False as from supply, and then
-- the next closure goes on from here.
fn follow t ref Tree, out ref buffer byte -> bool = {
  while t.stuck != 0 {
    let owner = t.stuck
    t.stuck = 0
    t.seeding = t.seeding + 1
    seed t owner
    if t.snapshot.need != 0 && !supply t out then return false
  }
  true
}

-- Write a definition once every name in it is known. A walk that wants
-- namespaces starts again when they are supplied. Each start but the first
-- has one namespace more at least, so there is an end to them. A chain of
-- types shows one file at a time, so follow it before the next walk.
fn read t ref Tree, i int, out ref buffer byte -> bool = {
  loop {
    t.snapshot.need = 0
    t.stuck = 0
    t.counts.tries = t.counts.tries + 1
    let ok = attempt t i out
    if t.snapshot.need == 0 then return ok
    t.counts.retries = t.counts.retries + 1
    if !supply t out || !follow t out then return false
  }
  false
}

-- Forget what an earlier walk of the definition bound.
fn clean t ref Tree, i int = {
  let end, _ = range t i
  for k in t.snapshot.definitions[i].token..end {
    t.scope.refs[k] = 0
    t.scope.refs[t.scope.half + k] = 0
    t.owners[k] = 0
  }
  t.nodes[i].seed = 0
}

-- Bind the names of one definition, then write its text and its edges. An
-- unresolved name stays as written, for the compiler to judge.
-- The rest is a guess then, and nothing that it finds is kept.
fn attempt t ref Tree, i int, out ref buffer byte -> bool = {
  if t.nodes[i].dirty then clean t i
  t.nodes[i].dirty = true
  t.seeding = t.seeding + 1
  seed t (u32 (i + 1))
  var source = parse.Input { t.text[0..t.text.len], t.unit.tokens[0..t.unit.tokens.len] }
  let d = t.snapshot.definitions[i]
  var args = buffer bind.Argument
  var sites = buffer bind.Call
  var imports = buffer unit.Import
  var aliases = buffer unit.Import
  var issues = buffer unit.Issue
  var messages = buffer byte
  var targets = buffer u32
  var names = unit.Names { imports = ref imports, aliases = ref aliases, issues = ref issues, messages = ref messages }
  t.work.top = 0
  t.stack.top = 0
  t.scope.imports = 0
  t.scope.operand = resolve.Visit
  let why = resolve.definition t.work t.types t.scope t.bindings args sites t.snapshot t.parser source i { n op field =>
    names.owner = 0
    names.preparing = t.snapshot.need != 0
    unit.reference names t.scope t.bindings t.snapshot t.parser source n op field
    if names.owner != 0 then seed t names.owner
    let token = int n.token
    let binds = op == resolve.BindValue || op == resolve.Local
    if !binds && !names.walked && n.kind == parse.Name && n.a == 0 && t.scope.refs[token] == 0 && (token == 0 || t.unit.tokens[token - 1].kind != lex.Full) then {
      let word = parse.spelling source token
      if lex.same word "print" then {
        for k in 0..resolve.PRINTERS { implied t source targets (resolve.printer_name k) }
      }
      if op == resolve.Head && lex.same word "monotime" then implied t source targets "MonoTime"
    }
    true
  }
  if t.snapshot.need != 0 then return false
  if why.len != 0 then {
    parse.put out why
    push out 10
    return false
  }
  for issue in issues { if issue.required then parse.put out messages[issue.start..issue.end] }
  if out.len != 0 then return false
  let _, end = range t i
  unit.constructors names t.bindings t.snapshot t.parser source t.scope (int d.node) end
  var bound = render.Names { t.scope.refs, t.snapshot, ref aliases, ref targets }
  var stored = render.Source { input = ref source, nodes = ref t.parser.nodes, stored = true, names = Some (ref bound) }
  t.output.size = 0
  var kind = arr 1 byte
  kind[0] = snapshot.TEXT
  render.write t.output kind
  t.output.column = 0
  comments t stored i
  render.definition t.output stored t.stack t.parser.nodes[int d.node]
  if t.output.overflow || t.output.size > snapshot.OBJECT_MAX then {
    parse.put out "lang: a definition's full form is larger than a graph object\n"
    t.output.overflow = false
    return false
  }
  let text = share t t.output.bytes[0..t.output.size]
  let first = t.edges.len
  for target in targets {
    if t.nodes[int target].mark == u32 (i + 1) then continue
    t.nodes[int target].mark = u32 (i + 1)
    push t.edges target
  }
  sort t t.edges[first..t.edges.len]
  t.nodes[i].text = text
  t.nodes[i].first = first
  t.nodes[i].stop = t.edges.len
  t.nodes[i].bound = true
  true
}

fn word data ref buffer byte, n u32 = { for i in 0..4 { push data (byte (n >> u32 i * 8 & 255)) } }

fn copy_hash data ref buffer byte, objects slice Object, id u32 = {
  let hash = objects[int id - 1].hash
  parse.put data hash
}

-- Write the group of one component. Its references outside are finished.
fn group t ref Tree, component slice u32, out ref buffer byte -> bool = {
  let first = t.members.len
  for id in component { push t.members id }
  let stop = t.members.len
  sort t t.members[first..stop]
  let start = t.data.len
  push t.data snapshot.GROUP
  word t.data (u32 (stop - first))
  for i in first..stop {
    let member = int t.members[i]
    let n = t.nodes[member]
    parse.put t.data (name t member)
    push t.data 0
    copy_hash t.data t.objects[0..t.objects.len] n.text
    word t.data (u32 (n.stop - n.first))
    for j in n.first..n.stop {
      let target = int t.edges[j]
      parse.put t.data (name t target)
      push t.data 0
      if t.nodes[target].low == DONE then copy_hash t.data t.objects[0..t.objects.len] t.nodes[target].object else parse.put t.data (arr 32 byte)
    }
  }
  if t.data.len - start > snapshot.OBJECT_MAX then {
    parse.put out "lang: a source group is larger than a graph object\n"
    return false
  }
  let id = finish t start first stop
  let hash = t.objects[int id - 1].hash
  for i in first..stop {
    let member = int t.members[i]
    t.nodes[member].object = id
    if stop - first == 1 then continue
    let at_member = t.data.len
    push t.data snapshot.MEMBER
    parse.put t.data hash
    word t.data (u32 (i - first))
    let selector = finish t at_member (int id) 0
    t.nodes[member].object = selector
  }
  for i in first..stop { t.nodes[int t.members[i]].low = DONE }
  true
}

-- Tarjan's walk, as in hash.compute. A definition is read when the walk
-- reaches it. On a refusal the unfinished ones are walked again for the
-- next root.
fn walk t ref Tree, root int, out ref buffer byte -> bool = {
  var path = buffer u32
  var stack = buffer u32
  var depth = 1
  var top = 0
  var serial = u32 0
  var ok = true
  push path (u32 root)
  while depth != 0 && ok {
    let id = int path[depth - 1]
    if t.nodes[id].index == 0 then {
      if !t.nodes[id].bound then ok = read t id out
      serial = serial + 1
      t.nodes[id].index = serial
      t.nodes[id].low = serial
      t.nodes[id].cursor = t.nodes[id].first
      if top == stack.len then push stack (u32 id) else stack[top] = u32 id
      top = top + 1
      if !ok then break
    }
    let n = t.nodes[id]
    if n.cursor < n.stop then {
      t.nodes[id].cursor = n.cursor + 1
      let target = t.edges[n.cursor]
      let child = t.nodes[int target]
      if child.index == 0 then {
        if depth == path.len then push path target else path[depth] = target
        depth = depth + 1
      } else if child.low != DONE && child.index < n.low then t.nodes[id].low = child.index
      continue
    }
    depth = depth - 1
    if n.low < n.index then {
      let parent = int path[depth - 1]
      if n.low < t.nodes[parent].low then t.nodes[parent].low = n.low
      continue
    }
    let end = top
    loop {
      top = top - 1
      if int stack[top] == id then break
    }
    ok = group t stack[top..end] out
    if !ok then top = end
  }
  if !ok then { for i in 0..top { t.nodes[int stack[i]].index = 0 } }
  ok
}

fn take t ref Tree, id u32, out ref buffer byte -> bool = {
  let object = t.objects[int id - 1]
  if object.seen == t.serial then return true
  if t.count == snapshot.OBJECTS then {
    parse.put out "source: closure exceeds "
    parse.decimal out snapshot.OBJECTS
    parse.put out " distinct objects ("
    parse.decimal out t.size
    parse.put out " bytes so far)\n"
    return false
  }
  if object.end - object.start > CLOSURE_MAX - t.size then {
    parse.put out "source: closure exceeds "
    parse.decimal out CLOSURE_MAX
    parse.put out " encoded bytes at object "
    parse.decimal out (t.count + 1)
    push out 10
    return false
  }
  t.size = t.size + object.end - object.start
  t.objects[int id - 1].seen = t.serial
  if t.count == t.order.len then push t.order id else t.order[t.count] = id
  t.count = t.count + 1
  true
}

-- Take the closure of a definition by its full name, for write. Returns
-- the bytes of its root and records or 0, with the reason or with wanted,
-- after which to call this again. Records are in
-- the order in which Source freezes them (lang/share.c).
fn closure t ref Tree, root str, out ref buffer byte -> int = {
  let s = t.snapshot
  if t.wanted != 0 then t.stuck = 0
  while t.wanted != 0 { next t }
  let top = s.spaces[1].flags
  if !t.framed && (top & snapshot.LISTED == 0 || top & (snapshot.WAITING | snapshot.REFUSED) != 0) then {
    s.need = 0
    snapshot.want s 1 (if top & snapshot.LISTED == 0 then snapshot.LIST else snapshot.READ)
    if !supply t out then return 0
  }
  if !follow t out then return 0
  var sym = bind.Symbol { }
  loop {
    t.snapshot.need = 0
    var source = parse.Input { t.text[0..t.text.len], t.unit.tokens[0..t.unit.tokens.len] }
    sym = bind.lookup t.bindings t.snapshot source root
    if t.snapshot.need == 0 then break
    if !supply t out then return 0
  }
  if sym.owner == 0 || sym.token != t.parser.nodes[int t.snapshot.definitions[int sym.owner - 1].node].token then {
    parse.put out root
    parse.put out ": no such definition\n"
    return 0
  }
  let index = int sym.owner - 1
  if t.nodes[index].low != DONE && !walk t index out then return 0
  t.count = 0
  t.serial = t.serial + 1
  t.size = 0
  var reason = buffer byte
  var ok = take t t.nodes[index].object reason
  var i = 0
  while ok && i < t.count {
    let object = t.objects[int t.order[i] - 1]
    let kind = t.data[object.start]
    if kind == snapshot.MEMBER then ok = take t (u32 object.first) reason
    if kind == snapshot.GROUP then {
      for j in object.first..object.stop {
        let n = t.nodes[int t.members[j]]
        ok = ok && take t n.text reason
        for k in n.first..n.stop {
          let target = t.nodes[int t.edges[k]]
          if target.object != 0 && !internal t object target.object then ok = ok && take t target.object reason
        }
      }
    }
    i = i + 1
  }
  if !ok then {
    parse.put out root
    parse.put out ": "
    parse.put out reason[0..reason.len]
    return 0
  }
  32 + t.size + 4 * t.count
}

-- Whether an object names a member of the group.
fn internal t ref Tree, owner Object, id u32 -> bool = {
  let object = t.objects[int id - 1]
  if t.data[object.start] == snapshot.MEMBER then t.objects[object.first - 1].start == owner.start else object.start == owner.start
}

fn write t ref Tree, dst view byte = {
  let hash = t.objects[int t.order[0] - 1].hash
  std.blit dst[0..32] hash
  var pos = 32
  for i in 0..t.count {
    let id = t.order[i]
    let object = t.objects[int id - 1]
    let n = object.end - object.start
    store dst pos (u32 n)
    std.blit dst[pos + 4..pos + 4 + n] t.data[object.start..object.end]
    pos = pos + 4 + n
  }
}

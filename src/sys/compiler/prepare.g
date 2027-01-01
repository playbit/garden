-- The source records of a definition, from an immutable directory of G
-- files. A program is prepared from what it reaches. Other definitions
-- are parsed and declared, never bound. Checking a whole tree is
-- unit.check_unit's.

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
  bound bool

const DONE u32 = 0xffffffff

-- The text objects by hash. There is one for a definition at most.
type Texts = rec memory cap Memory, slots view u32 in memory

fn texts -> Texts = {
  let memory = try memcreate (4 * 128 * 1024)
  let slots = try map u32 memory
  Texts { memory = memory, slots = slots }
}

type Tree = rec
  scope ref resolve.Scope,
  bindings ref bind.Bindings,
  snapshot ref snapshot.Snapshot,
  parser ref parse.Parser,
  input ref parse.Input,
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

-- A path names its file's namespace: std/fs.g is std.fs and prelude.g the
-- root. unit.definitions turns its slashes into dots.
fn frames data str, base str, u ref lex.Unit, files ref buffer unit.File, out ref buffer byte -> bool = {
  var pos = 0
  while pos < data.len {
    if data.len - pos < FRAME then return false
    let path = pos + FRAME
    let size = int (load u32 data pos)
    let len = int (load u32 data (pos + 4))
    if size < 3 || size > 1024 || size > data.len - path || len > data.len - path - size then return false
    let text = path + size
    let end = text + len
    let next = (end + 7) / 8 * 8
    if next > data.len then return false
    let name = data[path..text]
    if !lex.same name[size - 2..size] ".g" then return false
    let prefix = if lex.same name "prelude.g" then path else text - 1
    if !namespace data[path..prefix] base name out then return false
    push files unit.File { path, prefix, path, text, text, u.tokens.len }
    let issue = lex.scan_at u data[text..end] text
    if issue.len != 0 then {
      parse.put out issue
      push out 10
      return false
    }
    pos = next
  }
  files.len != 0
}

-- word/word. as a path spells a namespace. The last byte is the dot of .g.
fn namespace prefix str, base str, path str, out ref buffer byte -> bool = {
  var why = ""
  var start = 0
  var depth = 0
  for i in 0..prefix.len {
    let c = prefix[i]
    if c != 47 && i + 1 != prefix.len then {
      if i - start >= 64 || !lex.lower c && (i == start || !lex.digit c && c != 95) then why = "a namespace is a lower word with no capital, of at most 64 bytes"
      continue
    }
    if i == start then why = "a namespace is a lower word with no capital, of at most 64 bytes"
    if start == 0 && lex.same prefix[0..i] "prelude" then why = "prelude.g is the root namespace's file, so no namespace of the root is named prelude"
    depth = depth + 1
    if depth > 8 then why = "namespaces nest deeper than 8"
    start = i + 1
  }
  if why.len == 0 then return true
  parse.put out "lang: "
  parse.put out base
  parse.put out path
  parse.put out ": "
  parse.put out why
  push out 10
  false
}

-- Read the whole directory and give it to use. False when its source is
-- refused, with the reason. Every definition is declared, since what a
-- name means depends on each namespace around it.
-- The walk notes what a builtin expects of its arguments in the types.
fn directory data str, base str, out ref buffer byte, use_tree (fn ref Tree) -> bool = {
  var s = snapshot.create ()
  var u = lex.Unit { }
  var p = parse.Parser { }
  var text = buffer byte
  var files = buffer unit.File
  if !frames data base u files out then {
    if out.len == 0 then parse.put out "lang: malformed source directory\n"
    return false
  }
  if unit.definitions s data base files u p text out != 0 then return false
  var count = s.definitions.len
  for n in p.nodes { if n.kind == parse.Variant then count = count + 1 }
  if count > 65535 then {
    parse.put out "lang: too many definitions\n"
    return false
  }
  var input = parse.Input { text[0..text.len], u.tokens[0..u.tokens.len] }
  var b = bind.create (count + 1)
  let problem = unit.declarations b s p input true out
  parse.put out problem
  if out.len != 0 then return false
  var owners = buffer u32
  for _ in input.tokens { push owners 0 }
  b.owners = Some owners[0..owners.len]
  var scope = resolve.create input.tokens.len
  var imports = buffer unit.Import
  var aliases = buffer unit.Import
  var issues = buffer unit.Issue
  var messages = buffer byte
  {
    var names = unit.Names { imports = ref imports, aliases = ref aliases, issues = ref issues, messages = ref messages }
    unit.type_owners names scope b s p input
  }
  var nodes = buffer Node
  for _ in s.definitions { push nodes Node { } }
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
  var tree = Tree { scope = ref scope, bindings = ref b, snapshot = ref s, parser = ref p, input = ref input, types = ref table, work = ref work, output = ref output, stack = ref stack, nodes = ref nodes, edges = ref edges, objects = ref objects, data = ref bytes, members = ref members, texts = ref known, order = ref order }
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
  t.input.source[d.name..d.end]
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

fn implied t ref Tree, targets ref buffer u32, word str = {
  let sym = bind.lookup t.bindings t.snapshot t.input word
  if sym.owner != 0 then push targets (sym.owner - 1)
}

fn lines t ref Tree, first int, last int -> int = {
  var n = 0
  for i in int t.input.tokens[first].offset..int t.input.tokens[last].offset {
    if t.input.source[i] == 10 then n = n + 1
  }
  n
}

-- The first token of a definition, before its name.
fn head t ref Tree, i int -> int = {
  var start = t.snapshot.definitions[i].token - 1
  while t.input.tokens[start].kind == lex.Comment { start = start - 1 }
  var before_start = start - 1
  while before_start >= 0 && t.input.tokens[before_start].kind == lex.Comment {
    before_start = before_start - 1
  }
  if before_start < 0 then return start
  let kind = t.input.tokens[before_start].kind
  if kind == lex.Raw || kind == lex.Lower then before_start else start
}

-- A definition has the comment lines directly above it, those inside it,
-- the one beside its end and the lines under that one that an empty line
-- or the file's end follows (lang/parse.c). A line beside the end of the
-- definition above is that one's. Any other comment is the file's.
fn comments t ref Tree, source ref render.Source, i int = {
  let start = head t i
  var first = start
  while first > 0 && t.input.tokens[first - 1].kind == lex.Comment && lines t (first - 1) first == 1 {
    if first > 1 && t.input.tokens[first - 2].kind == lex.Semi && lines t (first - 2) (first - 1) == 0 then break
    first = first - 1
  }
  var semi = start
  let d = t.snapshot.definitions[i]
  if i + 1 < t.nodes.len && t.snapshot.definitions[i + 1].text == d.text then semi = head t (i + 1) else {
    while t.input.tokens[semi].kind != lex.End { semi = semi + 1 }
  }
  semi = semi - 1
  while t.input.tokens[semi].kind == lex.Comment { semi = semi - 1 }
  for token in first..semi {
    if t.input.tokens[token].kind == lex.Comment then render.comment t.output source (u32 token)
  }
  var next = semi + 1
  if t.input.tokens[next].kind != lex.Comment || lines t semi next != 0 then return
  render.comment t.output source (u32 next)
  next = next + 1
  if t.input.tokens[next].kind != lex.Comment || lines t semi next != 1 then return
  var end = next + 1
  while t.input.tokens[end].kind == lex.Comment && lines t (end - 1) end == 1 { end = end + 1 }
  if t.input.tokens[end].kind != lex.End && lines t (end - 1) end == 1 then return
  for token in next..end { render.comment t.output source (u32 token) }
}

-- Bind the names of one definition, then write its text and its edges. An
-- unresolved name stays as written, for the compiler to judge.
fn read t ref Tree, i int, out ref buffer byte -> bool = {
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
  let why = resolve.definition t.work t.types t.scope t.bindings args sites t.snapshot t.parser t.input i { n op field =>
    unit.reference names t.scope t.bindings t.snapshot t.parser t.input n op field
    let token = int n.token
    let binds = op == resolve.BindValue || op == resolve.Local
    if !binds && !names.walked && n.kind == parse.Name && n.a == 0 && t.scope.refs[token] == 0 && (token == 0 || t.input.tokens[token - 1].kind != lex.Full) then {
      let word = parse.spelling t.input token
      if lex.same word "print" then {
        for k in 0..resolve.PRINTERS { implied t targets (resolve.printer_name k) }
      }
      if op == resolve.Head && lex.same word "monotime" then implied t targets "MonoTime"
    }
    true
  }
  if why.len != 0 then {
    parse.put out why
    push out 10
    return false
  }
  for issue in issues { if issue.required then parse.put out messages[issue.start..issue.end] }
  if out.len != 0 then return false
  let end = if i + 1 == t.nodes.len then t.parser.nodes.len else int t.snapshot.definitions[i + 1].node
  unit.constructors names t.bindings t.snapshot t.parser t.input t.scope (int d.node) end
  var bound = render.Names { t.scope.refs, t.snapshot, ref aliases, ref targets }
  var source = render.Source { input = t.input, nodes = ref t.parser.nodes, stored = true, names = Some (ref bound) }
  t.output.size = 0
  var kind = arr 1 byte
  kind[0] = snapshot.TEXT
  render.write t.output kind
  t.output.column = 0
  comments t source i
  render.definition t.output source t.stack t.parser.nodes[int d.node]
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
-- the bytes of its root and records or 0, with the reason. Records are in
-- the order in which Source freezes them (lang/share.c).
fn closure t ref Tree, root str, out ref buffer byte -> int = {
  let sym = bind.lookup t.bindings t.snapshot t.input root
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

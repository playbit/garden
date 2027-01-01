-- A complete Source pack v2 payload in read-only Memory. The caller
-- supplies the pinned root. Offsets keep all names and texts in place.
const OBJECTS int = 16384

const BYTES int = 8 * 1024 * 1024
const OBJECT_MAX int = 1048535
const TEXT byte = 1
const GROUP byte = 4
const MEMBER byte = 5

type Object = rec
  start int,
  end int,
  hash arr 32 byte,
  visited int

type Definition = rec
  group int,
  index int,
  name int,
  end int,
  text int,
  first int,
  node u32,
  count int,
  hash arr 32 byte,
  edge u32,
  reverse u32,
  seen bool,
  mark u32,
  position u16,
  ordinary u16,
  first_call u32,
  end_call u32,
  sources u32,
  roles byte,
  deferred bool,
  projection_limit bool,
  unresolved bool,
  unresolved_signature bool,
  first_arg u32,
  end_arg u32,
  ns int,
  token int,
  sibling int

-- The flags of a namespace in a source directory. Its entries are known
-- once it is listed. One without a directory has none. A file waits until
-- a name may be in it, and is then declared or refused.
const LISTED byte = 1

const WAITING byte = 2
const DECLARED byte = 4
const REFUSED byte = 8

-- What a walk wants of it.
const LIST byte = 16

const READ byte = 32

-- The last five are of a source directory too.
type Namespace = rec
  start int,
  end int,
  depth int,
  first int,
  last int,
  parent int,
  flags byte,
  frame int,
  report int,
  wanted int

type Snapshot = rec
  table cap Memory,
  objects view Object in table,
  index cap Memory,
  slots view int in index,
  order view int in index,
  count int,
  used int,
  root int,
  standalone bool,
  names cap Memory,
  spaces view Namespace in names,
  space_count int,
  lookup cap Memory,
  found view u32 in lookup,
  recent int,
  need int,
  last int,
  definitions buffer Definition

const SPACES int = 1024

fn pages n int -> int = (n + 4095) / 4096 * 4096

-- One sentinel object plus page rounding. Each object is seven words and
-- each namespace ten. A mapped size is a multiple of both.
fn create spaces int, slots int -> Snapshot = {
  let names = try memcreate (80 * ((spaces + 255) / 256 * 256))
  let table_of_names = try map Namespace names
  let lookup = try memcreate (pages (4 * slots + 4))
  let found = try map u32 lookup
  let table = try memcreate (56 * (OBJECTS + 512))
  let objects = try map Object table
  let index = try memcreate (8 * 3 * OBJECTS)
  let words = try map int index
  Snapshot { names = names, spaces = table_of_names, lookup = lookup, found = found[0..slots], table = table, objects = objects, index = index, slots = words[0..2 * OBJECTS], order = words[2 * OBJECTS..words.len] }
}

-- Object IDs start at one. A zero edge denotes a reference within
-- the same recursive group. The table never exceeds half occupancy.
fn slot s ref Snapshot, hash str -> int = {
  var i = int (load u32 hash 0) % s.slots.len
  for _ in 0..s.slots.len {
    let id = s.slots[i]
    if id == 0 || lex.same s.objects[id].hash hash then return i
    i = (i + 1) % s.slots.len
  }
  panic "full source table"
}

fn inventory s ref Snapshot, data str -> str = {
  var pos = 0
  var total = 0
  while pos < data.len {
    if s.count == OBJECTS then return "too many source objects"
    if data.len - pos < 4 then return "truncated source record"
    let n = int (load u32 data pos)
    pos = pos + 4
    if n < 1 || n > OBJECT_MAX || n > data.len - pos then return "invalid source record length"
    total = total + n
    if total > BYTES then return "source pack too large"
    let hash = sha256 data[pos..pos + n]
    let i = slot s hash
    if s.slots[i] != 0 then return "duplicate source object"
    s.count = s.count + 1
    s.slots[i] = s.count
    s.objects[s.count] = Object { pos, pos + n, hash, 0 }
    pos = pos + n
  }
  ""
}

fn visit s ref Snapshot, hash str -> int = {
  let id = s.slots[slot s hash]
  if id > 0 && s.objects[id].visited == 0 then {
    s.objects[id].visited = 1
    s.order[s.used] = id
    s.used = s.used + 1
  }
  id
}

fn reference s ref Snapshot, data str, hash str -> int = {
  let id = visit s hash
  if id == 0 then return 0
  let obj = s.objects[id]
  if data[obj.start] == MEMBER then return id
  if data[obj.start] == GROUP && obj.end - obj.start >= 5 && load u32 data (obj.start + 1) == 1 then return id
  0
}

-- A full name has at most eight lowercase namespace components
-- and a final identifier. Names in each list are strictly ordered.
fn name_end data str, start int, limit int, prev str -> int = {
  var depth = 0
  var word = start
  var upper = false
  for i in start..limit {
    let c = data[i]
    if c == 0 || c == 46 then {
      if i == word then return 0
      if c == 0 then {
        for j in 0..prev.len {
          if j >= i - start || prev[j] > data[start + j] then return 0
          if prev[j] < data[start + j] then return i
        }
        return if prev.len < i - start then i else 0
      }
      if upper || depth == 8 then return 0
      word = i + 1
      depth = depth + 1
    } else {
      if i - word >= 64 || !lex.word c || i == word && !lex.letter c then return 0
      if lex.upper c then upper = true
    }
  }
  0
}

fn group s ref Snapshot, data str, id int, root_index int -> str = {
  let obj = s.objects[id]
  if obj.end - obj.start < 5 then return "short source group"
  let count = int (load u32 data (obj.start + 1))
  if count == 0 || count > OBJECTS || count > 65535 - s.definitions.len then return "invalid source group size"
  var pos = obj.start + 5
  var prev = data[0..0]
  for j in 0..count {
    let end = name_end data pos obj.end prev
    if end == 0 || obj.end - end < 37 then return "bad source member"
    prev = data[pos..end]
    let text = visit s data[end + 1..end + 33]
    if text == 0 || data[s.objects[text].start] != TEXT then return "missing source text"
    let n = int (load u32 data (end + 33))
    if j == root_index then s.root = s.definitions.len
    push s.definitions Definition { group = id, index = j, name = pos, end = end, text = text, first = end + 37, count = n }
    pos = end + 37
    var last = data[0..0]
    for _ in 0..n {
      let stop = name_end data pos obj.end last
      if stop == 0 || obj.end - stop < 33 then return "bad source edge"
      last = data[pos..stop]
      let hash = data[stop + 1..stop + 33]
      if !lex.same hash (arr 32 byte) && reference s data hash == 0 then return "missing source reference"
      pos = stop + 33
    }
  }
  if pos != obj.end then return "trailing source group bytes"
  ""
}

-- Resolve object links once. Semantic checking of the supplied bindings
-- against names in the parsed definitions follows the read.
fn read s ref Snapshot, data str, root str, initializers str -> str = {
  let why = inventory s data
  if why.len > 0 then return why
  if root.len != 32 || reference s data root != 1 then return "wrong source root"
  if initializers.len % 32 != 0 || initializers.len / 32 > OBJECTS then return "bad initializer list"
  s.standalone = initializers.len != 0
  for k in 0..initializers.len / 32 {
    if reference s data initializers[k * 32..k * 32 + 32] == 0 then return "missing initializer"
  }
  var root_group = 1
  var root_index = 0
  var i = 0
  while i < s.used {
    let id = s.order[i]
    let obj = s.objects[id]
    let p = obj.start
    match data[p] {
      TEXT => {
        if data[obj.end - 1] != 10 then return "source text missing newline"
        for j in p + 1..obj.end { if data[j] == 0 then return "zero in source text" }
      }
      MEMBER => {
        if obj.end - p != 37 then return "bad source selector"
        let target = visit s data[p + 1..p + 33]
        if target == 0 then return "missing source group"
        let g = s.objects[target]
        if g.end - g.start < 5 || data[g.start] != GROUP then return "bad selector group"
        let count = int (load u32 data (g.start + 1))
        let index = int (load u32 data (p + 33))
        if count < 2 || index >= count then return "bad source index"
        if id == 1 then {
          root_group = target
          root_index = index
        }
      }
      GROUP => {
        let error = group s data id (if id == root_group then root_index else -1)
        if error.len > 0 then return error
      }
      _ => return "bad source kind"
    }
    i = i + 1
  }
  if s.used != s.count then return "unreachable source object"
  ""
}

fn add s ref Snapshot, entry Namespace = {
  s.spaces[s.space_count] = entry
  s.space_count = s.space_count + 1
}

-- The namespace of a name without its last dot, or 0. found is a hash
-- table of a source directory's namespaces.
fn find s ref Snapshot, data str, name str -> int = {
  if name.len == 0 then return 1
  let hash = sha256 name
  var i = int (load u32 hash 0) % s.found.len
  while s.found[i] != 0 {
    let ns = s.spaces[int s.found[i]]
    if ns.end - ns.start == name.len + 1 && lex.same data[ns.start..ns.end - 1] name then return int s.found[i]
    i = (i + 1) % s.found.len
  }
  0
}

fn enter s ref Snapshot, data str, entry Namespace = {
  let hash = sha256 data[entry.start..entry.end - 1]
  var i = int (load u32 hash 0) % s.found.len
  while s.found[i] != 0 { i = (i + 1) % s.found.len }
  s.found[i] = u32 s.space_count
  add s entry
}

fn above name str -> int = {
  var end = name.len
  while end > 0 && name[end - 1] != 46 { end = end - 1 }
  if end == 0 then 0 else end - 1
}

-- Ask for a namespace to be listed or its file to be read. need is the
-- first one asked for and each has the next. A file's own directory is
-- listed first, since no definition may have the name of a child.
fn want s ref Snapshot, id int, what byte = {
  let ns = ref s.spaces[id]
  if ns.flags & (LIST | READ) == 0 then {
    if s.need == 0 then s.need = id else s.spaces[s.last].wanted = id
    s.last = id
    ns.wanted = 0
  }
  ns.flags = ns.flags | (if what == READ && ns.flags & LISTED == 0 then LIST | READ else what)
}

-- As find, for one who may know only some directories. A name is present
-- or absent once every directory above it is listed. Until then it wants
-- those that are not. The reader lists them and asks again.
fn consult s ref Snapshot, data str, name str -> int = {
  let id = find s data name
  var parent = s.spaces[id].parent
  if id == 0 then {
    var end = name.len
    while parent == 0 {
      end = above name[0..end]
      parent = find s data name[0..end]
    }
  }
  var known = true
  while parent != 0 {
    if s.spaces[parent].flags & LISTED == 0 then {
      want s parent LIST
      known = false
    }
    parent = s.spaces[parent].parent
  }
  if known then id else 0
}

-- Index all prefixes, including directories without a file. As in
-- tree_ns, slot zero is absent and the root occupies index one.
fn namespaces s ref Snapshot, data str -> str = {
  var slots = arr 2048 u32
  s.spaces[1].depth = 1
  s.space_count = 2
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    var ns = 1
    var depth = 0
    for j in d.name..d.end {
      if data[j] != 46 then continue
      depth = depth + 1
      let prefix = data[d.name..j + 1]
      if lex.same prefix "prelude." then return "reserved prelude namespace"
      let hash = sha256 prefix
      var at_slot = int (load u32 hash 0) % slots.len
      while slots[at_slot] != 0 {
        let existing = s.spaces[int slots[at_slot]]
        if lex.same data[existing.start..existing.end] prefix then break
        at_slot = (at_slot + 1) % slots.len
      }
      if slots[at_slot] == 0 then {
        if s.space_count == SPACES then return "more than 1024 namespaces"
        slots[at_slot] = u32 s.space_count
        add s { start = d.name, end = j + 1, depth = depth }
      }
      ns = int slots[at_slot]
    }
    s.definitions[i].ns = ns
    let last = s.spaces[ns].last
    if last == 0 then s.spaces[ns].first = i + 1 else s.definitions[last - 1].sibling = i + 1
    s.spaces[ns].last = i + 1
  }
  ""
}

-- Source visits directories breadth first and files in byte order.
-- The root definitions share prelude.g with no directory above it.
fn before data str, a Namespace, b Namespace -> bool = {
  if a.depth != b.depth then return a.depth < b.depth
  let x = if a.end == 0 then "prelude." else data[a.start..a.end]
  let y = if b.end == 0 then "prelude." else data[b.start..b.end]
  for i in 0..x.len {
    if i == y.len then return false
    if x[i] != y[i] then return x[i] < y[i]
  }
  x.len < y.len
}

fn file s ref Snapshot, input ref parse.Input, p ref parse.Parser, ns Namespace -> str = {
  let data = input.source
  var line = 1
  var count = 0
  var member = ns.first
  while member != 0 {
    let i = member - 1
    let d = s.definitions[i]
    let obj = s.objects[d.text]
    p.pos = d.token
    p.site = parse.Site { ns.start, ns.end, obj.start + 1, line }
    parse.file p input "" None
    if p.fault != parse.OK then return "invalid stored syntax"
    if p.first == 0 || p.nodes[int p.first].next != 0 || p.comments != 0 then return "expected one stored definition"
    var start = d.end
    while start > d.name && data[start - 1] != 46 { start = start - 1 }
    let word = parse.spelling input (int p.nodes[int p.first].token)
    if !lex.same word data[start..d.end] then return "wrong stored definition name"
    s.definitions[i].node = p.first
    line = line + 1
    for b in data[obj.start + 1..obj.end] { if b == 10 then line = line + 1 }
    count = count + 1
    member = d.sibling
    if count > 4096 then {
      if member != 0 then {
        let next = s.definitions[member - 1]
        p.site.source = s.objects[next.text].start + 1
        p.site.line = line
        p.pos = next.token
        while parse.kind p input == lex.Comment { p.pos = p.pos + 1 }
      }
      parse.entries_limit p
      return "invalid stored syntax"
    }
  }
  ""
}

-- Each member owns exactly one syntax root. Separate End tokens keep
-- adjacent members independent, even when their texts share storage.
-- Stored names predate the keyword. A full form has no use directives.
-- A single logical file has a blank line between definitions
-- and only one End token. The other sentinels are reader overhead.
fn syntax s ref Snapshot, data view byte, u ref lex.Unit, p ref parse.Parser -> str = {
  let error = namespaces s data
  if error.len != 0 then return error
  for index in 0..s.definitions.len {
    let d = s.definitions[index]
    let obj = s.objects[d.text]
    if s.spaces[d.ns].first != index + 1 then {
      u.extra_ends = u.extra_ends + 1
      u.bytes = u.bytes + 1
    }
    s.definitions[index].token = u.tokens.len
    let first = u.tokens.len
    let why = lex.scan_at u data[obj.start + 1..obj.end] (obj.start + 1)
    if why.len != 0 then return why
    for i in first..u.tokens.len {
      if u.tokens[i].kind == lex.Use then u.tokens[i].kind = lex.Lower
    }
  }
  var files = buffer 1024 int
  for i in 1..s.space_count {
    if s.spaces[i].first == 0 then continue
    var j = files.len
    push files i
    while j > 0 && before data s.spaces[i] s.spaces[files[j - 1]] {
      files[j] = files[j - 1]
      j = j - 1
    }
    files[j] = i
  }
  var input = parse.Input { data, u.tokens[0..u.tokens.len] }
  for i in files {
    let why = file s input p s.spaces[i]
    if why.len != 0 then return why
  }
  var source = render.Source { input = ref input, nodes = ref p.nodes, stored = true }
  var out = render.Output { }
  var stack = render.Stack { }
  for d in s.definitions {
    out.size = 0
    out.column = 0
    render.file out source stack d.node 0
    let obj = s.objects[d.text]
    if out.overflow || !lex.same out.bytes[0..out.size] data[obj.start + 1..obj.end] then return "noncanonical stored definition"
  }
  ""
}

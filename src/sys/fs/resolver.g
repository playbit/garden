-- Projection of complete groups from one filesystem. The local mount interns
-- full filesystem IDs and uses canonical descriptors as opaque body values.
-- Stamp orders equal clocks by the two epoch words, then sequence.
type Stamp = rec clock u64, replica std.fs.Epoch, seq u64

type File = rec fs int, id int
type Value = rec stamp Stamp, bytes str
type Alias = rec stamp Stamp, target File
type Fields = rec body Value, kind Value, alias Alias
type Op = enum#u32 Birth#0 | Change#1 | Move#2 | Fallback#3 | Delete#4

-- Direct facts carry their author's selected base with just changed fields
-- restamped. A fallback only changes an edge's rank. Origin names the edit
-- whose author and captured label requested its basename.
type Fact = rec
  op Op,
  id int,
  fields Fields,
  parent int,
  name str,
  rank u64,
  origin Stamp

type Edit = rec
  stamp Stamp,
  fs int,
  author u64,
  label str,
  context slice Stamp

-- Known dependencies are stable group-slot bits. Only dependencies still in
-- transit need full stamps. Expand the exact event for delivery or admission.
type Group = rec
  edit Edit,
  start int,
  count int,
  known slice u64

-- The edges of one child are a chain. Its row has the first, plus one.
type Edge = rec
  next int,
  child int,
  parent int,
  name str,
  rank u64,
  stamp Stamp,
  origin Stamp

type Row = rec
  file File,
  parent int,
  name str,
  fields Fields,
  children bool,
  active bool,
  maxrank u64,
  fallback bool,
  direct Stamp,
  requested str,
  origin Stamp

type Head = rec id int, body Value, group int

type Work = rec
  facts int,
  edges int,
  comparisons int,
  rejected int

fn same a Stamp, b Stamp -> bool = a.clock == b.clock && a.replica[0] == b.replica[0] && a.replica[1] == b.replica[1] && a.seq == b.seq
fn later a Stamp, b Stamp -> bool = a.clock > b.clock || a.clock == b.clock && (a.replica[0] > b.replica[0] || a.replica[0] == b.replica[0] && (a.replica[1] > b.replica[1] || a.replica[1] == b.replica[1] && a.seq > b.seq))

fn equal a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

fn samefile a File, b File -> bool = a.fs == b.fs && a.id == b.id
fn validtarget target File -> bool = target.fs == 0 && target.id == 0 || target.fs > 0 && target.id > 0
fn samevalue a ref Value, b ref Value -> bool = same a.stamp b.stamp && equal a.bytes b.bytes
fn samealias a Alias, b Alias -> bool = same a.stamp b.stamp && samefile a.target b.target
fn samefields a ref Fields, b ref Fields -> bool = samevalue a.body b.body && samevalue a.kind b.kind && samealias a.alias b.alias
fn unset v ref Value -> bool = same v.stamp { } && v.bytes.len == 0
fn blank f ref Fields -> bool = unset f.body && unset f.kind && samealias f.alias { }
fn samefact a ref Fact, b ref Fact -> bool = a.op == b.op && a.id == b.id && samefields a.fields b.fields && a.parent == b.parent && equal a.name b.name && a.rank == b.rank && same a.origin b.origin

fn includes ctx slice Stamp, stamp Stamp -> bool = {
  for v in ctx { if same v stamp then return true }
  false
}

fn observed edit ref Edit, stamp Stamp -> bool = same edit.stamp stamp || includes edit.context stamp

-- This boundary takes already authorized facts. Reject a missing witness,
-- an empty metadata edit, or two effects competing for the same identity
-- inside one publication before extending either log.
fn valid edit ref Edit, f ref Fact -> bool = {
  if f.id <= 0 || f.id == 1 && f.op != Change then return false
  let s = ref f.fields
  if !validtarget s.alias.target || !names.utf8 s.kind.bytes then return false
  if !observed edit s.body.stamp && !unset s.body then return false
  if !observed edit s.kind.stamp && !unset s.kind then return false
  if !observed edit s.alias.stamp && !samealias s.alias { } then return false
  let location = f.parent > 0 && f.parent != f.id && f.rank > 0 && names.component f.name
  let unplaced = f.parent == 0 && f.name.len == 0 && f.rank == 0 && same f.origin { }
  let body = same s.body.stamp edit.stamp
  let kind = same s.kind.stamp edit.stamp
  let alias = same s.alias.stamp edit.stamp
  match f.op {
    Birth => location && f.rank == 1 && same f.origin edit.stamp
    Move => location && same f.origin edit.stamp && !body && !kind && !alias
    Change => unplaced && (body || kind || alias) && (!body || s.body.bytes.len > 0) && (!alias || !body && !kind)
    Fallback => location && includes edit.context f.origin && blank s
    Delete => unplaced && blank s
  }
}

fn sees g ref Group, slot int, stamp Stamp -> bool = {
  let word = slot / 64
  if word < g.known.len && g.known[word] & u64 1 << u64 (slot % 64) != 0 then return true
  includes g.edit.context stamp
}

fn expanded groups view Group, g Group -> Edit = {
  var edit = g.edit
  var ctx = buffer Stamp
  for i in 0..groups.len {
    let s = groups[i].edit.stamp
    let word = i / 64
    if word < g.known.len && g.known[word] & u64 1 << u64 (i % 64) != 0 then push ctx s
  }
  for dep in edit.context { push ctx dep }
  for i in 1..ctx.len {
    let s = ctx[i]
    var j = i
    while j > 0 && later ctx[j - 1] s {
      ctx[j] = ctx[j - 1]
      j = j - 1
    }
    ctx[j] = s
  }
  edit.context = ctx
  edit
}

-- Context is an exact set ordered by stamp. Clocks must exceed all inputs.
fn wellformed edit ref Edit, changes view Fact -> bool = {
  if edit.fs <= 0 || edit.stamp.clock == 0 || edit.stamp.seq == 0 || changes.len == 0 || !names.utf8 edit.label then return false
  var prior = Stamp { }
  for dep in edit.context {
    if dep.clock == 0 || dep.clock >= edit.stamp.clock || !later dep prior then return false
    prior = dep
  }
  for i in 0..changes.len {
    if !valid edit changes[i] then return false
    for j in 0..i { if changes[i].id == changes[j].id then return false }
  }
  true
}

-- Append once, or reject an incompatible identity without changing history.
fn receive groups ref buffer Group, facts ref buffer Fact, edit Edit, changes view Fact -> bool = {
  var stored = edit
  if !wellformed stored changes then return false
  for g in groups {
    if g.edit.fs != edit.fs then return false
    if g.edit.stamp.replica[0] != edit.stamp.replica[0] || g.edit.stamp.replica[1] != edit.stamp.replica[1] || g.edit.stamp.seq != edit.stamp.seq then continue
    let held = expanded groups g
    if !same g.edit.stamp edit.stamp || g.edit.author != edit.author || !equal g.edit.label edit.label || g.count != changes.len || held.context.len != edit.context.len then return false
    for i in 0..g.count { if !samefact facts[g.start + i] changes[i] then return false }
    for i in 0..edit.context.len { if !same held.context[i] edit.context[i] then return false }
    return true
  }
  let start = facts.len
  for f in changes { push facts f }
  var missing = buffer Stamp
  var known = buffer u64
  var next = 0
  for dep in edit.context {
    let slot = groupnear groups dep next 1
    if slot < 0 then push missing dep else {
      next = slot + 1
      let word = slot / 64
      while known.len <= word { push known 0 }
      known[word] = known[word] | u64 1 << u64 (slot % 64)
    }
  }
  stored.context = missing
  push groups Group { stored, start, changes.len, known }
  true
}

fn groupof groups view Group, stamp Stamp -> int = {
  for i in 0..groups.len { if same groups[i].edit.stamp stamp then return i }
  -1
}

-- A context and the groups are nearly in the same order. A walk along one
-- searches the other from its last match, by 1 or -1 and then around.
fn groupnear groups view Group, stamp Stamp, start int, step int -> int = {
  var i = start
  for _ in 0..groups.len {
    if i < 0 then i = groups.len - 1 else if i >= groups.len then i = 0
    if same groups[i].edit.stamp stamp then return i
    i = i + step
  }
  -1
}

-- Inherited values must match the author's selected fields, including a
-- provisional ancestor's absent body. Only changed metadata gets a new stamp.
fn witnesses base ref Fields, input ref Fields, stamp Stamp -> bool = {
  if !same input.body.stamp stamp && !samevalue base.body input.body then return false
  if same input.kind.stamp stamp then {
    if equal base.kind.bytes input.kind.bytes then return false
  } else if !samevalue base.kind input.kind then return false
  if same input.alias.stamp stamp then return !samefile base.alias.target input.alias.target
  samealias base.alias input.alias
}

-- Follow a proposed parent chain. Without the author's base, a path may
-- end at an external parent. A cycle or deleted parent inside the group
-- is already conclusive. A complete base must reach the physical root.
fn rootedchange rows view Row, changes view Fact, checked view bool, fs int, parentid int, partial bool -> bool = {
  var parent = parentid
  for _ in 0..rows.len + changes.len {
    if parent == 1 then return true
    var placed = false
    for k in 0..changes.len {
      let f = ref changes[k]
      if f.id != parent then continue
      if checked[k] then return true
      if f.op == Delete then return false
      if f.op != Change then {
        parent = f.parent
        placed = true
      }
      break
    }
    if placed then continue
    let i = rowof rows File { fs, parent }
    if i < 0 then return partial
    parent = rows[i].parent
  }
  false
}

-- Check what the statement establishes even when some dependencies are
-- absent. Each successive rank needs a later clock. A fallback already
-- has a chosen edge and a different preferred edge.
fn validgroup rows view Row, changes view Fact, edit ref Edit, partial bool -> bool = {
  var checked = buffer bool
  var moved = false
  var fallback = false
  var maxrank = u64 1
  var clock = u64 0
  for dep in edit.context {
    if dep.clock != clock then maxrank = maxrank + 1
    clock = dep.clock
  }
  for _ in 0..changes.len { push checked false }
  for i in 0..changes.len {
    let f = ref changes[i]
    if f.op == Delete then continue
    if f.op == Change then {
      if same f.fields.alias.stamp edit.stamp && f.fields.alias.target.id > 0 then {
        for k in 0..changes.len { if changes[k].parent == f.id then return false }
      }
      continue
    }
    if f.op == Birth then {
      var none = Fields { }
      if !witnesses none f.fields edit.stamp then return false
    } else {
      if f.rank < 2 || f.rank > maxrank || f.op == Fallback && f.rank < 3 then return false
      if f.op == Move then moved = true else fallback = true
    }
    if !rootedchange rows changes checked edit.fs f.parent partial then return false
    checked[i] = true
  }
  !fallback || moved
}

fn effect changes view Fact, id int -> int = {
  for i in 0..changes.len { if changes[i].id == id then return i }
  -1
}

-- A move may put a file under a chain born in the same group. Its old and
-- new paths reaffirm only the fallback bindings the author traversed.
fn fallbacks rows view Row, changes view Fact, fs int -> bool = {
  for n in 0..rows.len {
    let ancestor = ref rows[n]
    if !ancestor.fallback then continue
    var needed = false
    for j in 0..changes.len {
      let m = ref changes[j]
      if m.op != Move then continue
      let old = rows[rowof rows File { fs, m.id }].parent
      var dest = m.parent
      for _ in 0..changes.len {
        let k = effect changes dest
        if k < 0 || changes[k].op != Birth then break
        dest = changes[k].parent
      }
      if index.below rows File { fs, old } ancestor.file || index.below rows File { fs, dest } ancestor.file then needed = true
    }
    let k = effect changes ancestor.file.id
    if k >= 0 && changes[k].op == Move then continue
    if needed != (k >= 0 && changes[k].op == Fallback) then return false
  }
  true
}

fn validbase rows view Row, changes view Fact, edit ref Edit -> bool = {
  for n in 0..changes.len {
    let f = ref changes[n]
    let i = rowof rows File { edit.fs, f.id }
    if f.op != Birth && i < 0 then return false
    match f.op {
      Birth => { if i >= 0 then return false }
      Change => {
        let r = ref rows[i]
        if !witnesses r.fields f.fields edit.stamp then return false
        let aliaschanged = same f.fields.alias.stamp edit.stamp
        if r.active && !aliaschanged then return false
        if aliaschanged && f.fields.alias.target.id > 0 && r.children then return false
      }
      Move => {
        let r = ref rows[i]
        if !samefields r.fields f.fields || f.parent == r.parent && equal f.name r.name then return false
      }
      Fallback => {
        let r = ref rows[i]
        if !r.fallback || f.parent != r.parent || !equal f.name r.requested || !same f.origin r.origin then return false
      }
      Delete => {
        for j in 0..rows.len {
          let child = ref rows[j]
          if child.parent != f.id then continue
          let k = effect changes child.file.id
          if k < 0 || changes[k].op != Delete then return false
        }
      }
    }
    if f.op == Change || f.op == Delete then continue
    if f.op != Birth && (rows[i].maxrank == 0xFFFFFFFFFFFFFFFF || f.rank != rows[i].maxrank + 1) then return false
    let parent = rowof rows File { edit.fs, f.parent }
    if parent >= 0 && rows[parent].active then {
      let k = effect changes f.parent
      if k < 0 || changes[k].op != Change || changes[k].fields.alias.target.id != 0 then return false
    }
  }
  validgroup rows changes edit false && fallbacks rows changes edit.fs
}

type Admission = enum#u32 Pending#0 | Ready#1 | Rejected#2

fn admission groups view Group, facts view Fact, status view Admission, g Group, work ref Work -> Admission = {
  var edit = expanded groups g
  for dep in edit.context {
    let j = groupof groups dep
    if j < 0 || status[j] == Pending then return Pending
    if status[j] == Rejected then return Rejected
    let predecessor = expanded groups groups[j]
    for ancestor in predecessor.context { if !includes edit.context ancestor then return Rejected }
  }
  var context = buffer Admission
  for observed in groups {
    push context (if includes edit.context observed.edit.stamp then Ready else Pending)
  }
  for k in g.start..g.start + g.count {
    if facts[k].op != Birth then continue
    for j in 0..groups.len {
      if context[j] != Ready then continue
      for n in groups[j].start..groups[j].start + groups[j].count {
        if facts[n].op == Birth && facts[n].id == facts[k].id then return Rejected
      }
    }
  }
  var base = buffer Row
  var heads = buffer Head
  if !snapshot g.edit.fs groups facts context base heads work then return Rejected
  if validbase base facts[g.start..g.start + g.count] edit then Ready else Rejected
}

-- A bad base witness rejects the whole group and any group that depends on
-- it. Unrelated complete groups remain publishable. Delivery can leave
-- either group or its prerequisites in transit across a projection.
fn admitted groups view Group, facts view Fact, status view Admission, work ref Work = {
  for _ in 0..groups.len {
    var changed = false
    for i in 0..groups.len {
      if status[i] != Pending then continue
      let next = admission groups facts status groups[i] work
      if next != Pending then {
        status[i] = next
        changed = true
        if next == Rejected then work.rejected = work.rejected + 1
      }
    }
    if !changed then break
  }
}

-- A snapshot's rows and heads are in the order of their File IDs. The rows of
-- several filesystems are too, one filesystem after another.
fn rowof rows view Row, file File -> int = {
  var low = 0
  var high = rows.len
  while low < high {
    let mid = (low + high) / 2
    let f = rows[mid].file
    if f.fs < file.fs || f.fs == file.fs && f.id < file.id then low = mid + 1 else high = mid
  }
  if low < rows.len && samefile rows[low].file file then low else -1
}

fn headof heads view Head, id int -> int = {
  var low = 0
  var high = heads.len
  while low < high {
    let mid = (low + high) / 2
    if heads[mid].id < id then low = mid + 1 else high = mid
  }
  low
}

-- The File IDs that these groups name, once each and in order. A project's
-- births are nearly in that order already.
fn named groups view Group, facts view Fact, status view Admission -> buffer int = {
  var ids = buffer int
  push ids 1
  for j in 0..groups.len {
    if status[j] != Ready then continue
    for k in groups[j].start..groups[j].start + groups[j].count {
      if facts[k].op == Delete then continue
      let id = facts[k].id
      var low = 0
      var high = ids.len
      while low < high {
        let mid = (low + high) / 2
        if ids[mid] < id then low = mid + 1 else high = mid
      }
      if low < ids.len && ids[low] == id then continue
      push ids id
      var i = ids.len - 1
      while i > low {
        ids[i] = ids[i - 1]
        i = i - 1
      }
      ids[low] = id
    }
  }
  ids
}

fn mergefields into ref Fields, f ref Fields = {
  if later f.body.stamp into.body.stamp then into.body = f.body
  if later f.kind.stamp into.kind.stamp then into.kind = f.kind
  if later f.alias.stamp into.alias.stamp then into.alias = f.alias
}

type Removal = rec id int, group int

-- A delete covers what its author had seen. In a catalogue it is final: the
-- identity stays closed, whatever arrives later for it.

fn covered groups view Group, removals view Removal, id int, slot int, stamp Stamp -> bool = {
  for d in removals {
    if d.id == id && (collection.catalogued groups[d.group].edit.stamp || sees (ref groups[d.group]) slot stamp) then return true
  }
  false
}

-- One candidate per distinct parent; idempotent even when the best fallback
-- and the direct request were learned on different replicas.
fn addedge edges ref buffer Edge, first ref int, e ref Edge, work ref Work = {
  e.next = copy first
  var link = copy first
  while link != 0 {
    work.comparisons = work.comparisons + 1
    let old = ref edges[link - 1]
    if old.parent == e.parent then {
      e.next = old.next
      if e.rank > old.rank || e.rank == old.rank && later e.stamp old.stamp then edges[link - 1] = copy e
      return
    }
    link = old.next
  }
  push edges (copy e)
  first = edges.len
}

fn preferred a ref Edge, b ref Edge -> bool = a.rank > b.rank || a.rank == b.rank && (a.parent < b.parent || a.parent == b.parent && a.child < b.child)

-- Grow the rooted component along preferred edges first. Only break a
-- remaining cycle after exhausting every such path to the permanent root.
fn parents rows view Row, edges view Edge, places view Place, work ref Work -> bool = {
  var choice = buffer int
  var rooted = buffer bool
  for _ in 0..rows.len {
    push choice (-1)
    push rooted false
  }
  rooted[0] = true
  for i in 1..rows.len {
    var link = places[i].first
    while link != 0 {
      work.comparisons = work.comparisons + 1
      if choice[i] < 0 || preferred edges[link - 1] edges[choice[i]] then choice[i] = link - 1
      link = edges[link - 1].next
    }
    if choice[i] < 0 then return false
  }
  for _ in 1..rows.len {
    var changed = false
    for i in 1..rows.len {
      if rooted[i] then continue
      let p = rowof rows File { rows[0].file.fs, edges[choice[i]].parent }
      if p >= 0 && rooted[p] then {
        rooted[i] = true
        changed = true
      }
    }
    if !changed then break
  }
  for _ in 1..rows.len {
    var best = -1
    var child = -1
    for k in 0..edges.len {
      work.comparisons = work.comparisons + 1
      let e = ref edges[k]
      let i = rowof rows File { rows[0].file.fs, e.child }
      let p = rowof rows File { rows[0].file.fs, e.parent }
      if i > 0 && !rooted[i] && p >= 0 && rooted[p] && (best < 0 || preferred e edges[best]) then {
        best = k
        child = i
      }
    }
    if best < 0 then break
    rows[child].fallback = choice[child] != best
    choice[child] = best
    rooted[child] = true
  }
  for i in 1..rows.len {
    if !rooted[i] then return false
    let edge = ref edges[choice[i]]
    rows[i].parent = edge.parent
    rows[i].name = edge.name
    rows[i].origin = edge.origin
    rows[i].requested = edge.name
  }
  true
}

-- A selected move base may carry an earlier assignment; only an actual
-- later body assignment can supersede a concurrent recovery head.
-- Most assignments supersede one head. Take its place, since dropping
-- it would copy every head of the project for every save.
fn candidate heads ref buffer Head, groups view Group, slot int, id int, body ref Value = {
  if body.stamp.clock == 0 || body.bytes.len == 0 then return
  let e = if same body.stamp groups[slot].edit.stamp then slot else groupof groups body.stamp
  assert e >= 0
  var j = -1
  var several = false
  for i in headof heads id..heads.len {
    let h = ref heads[i]
    if h.id != id then break
    if same h.body.stamp body.stamp || sees (ref groups[h.group]) e body.stamp then return
    if sees (ref groups[e]) h.group h.body.stamp then {
      several = j >= 0
      j = i
    }
  }
  if several then {
    var keep = buffer Head
    for i in 0..heads.len {
      let h = ref heads[i]
      if h.id != id || !sees (ref groups[e]) h.group h.body.stamp then push keep (copy h)
    }
    heads = keep
    j = -1
  }
  if j < 0 then {
    j = heads.len
    push heads Head { id, copy body, e }
  }
  while j > 0 && (heads[j - 1].id > id || heads[j - 1].id == id && later heads[j - 1].body.stamp body.stamp) {
    heads[j] = heads[j - 1]
    j = j - 1
  }
  while j + 1 < heads.len && heads[j + 1].id == id && later body.stamp heads[j + 1].body.stamp {
    heads[j] = heads[j + 1]
    j = j + 1
  }
  heads[j] = Head { id, copy body, e }
}

-- Use the same projection for the author's selected base and for the merged
-- generation. Admission precedes both; constructing a snapshot never admits
-- a group recursively. False leaves out and revisions as they were.
-- Whether a row is in the snapshot, and its first edge plus one.
type Place = rec live bool, first int

fn snapshot fs int, groups view Group, facts view Fact, status view Admission, out ref buffer Row, revisions ref buffer Head, work ref Work -> bool = {
  var rows = buffer Row
  var heads = buffer Head
  var edges = buffer Edge
  var places = buffer Place
  for id in named groups facts status {
    push rows Row { file = File { fs, id } }
    push places Place { id == 1, 0 }
  }
  var removals = buffer Removal
  for j in 0..groups.len {
    if status[j] != Ready then continue
    let g = ref groups[j]
    for k in g.start..g.start + g.count {
      if facts[k].op == Delete then push removals Removal { facts[k].id, j }
    }
  }
  for j in 0..groups.len {
    let g = ref groups[j]
    if g.edit.fs != fs then return false
    if status[j] != Ready then continue
    for k in g.start..g.start + g.count {
      let f = ref facts[k]
      work.facts = work.facts + 1
      if f.op == Delete then continue
      let i = rowof rows File { fs, f.id }
      if f.op == Birth || f.op == Move || f.op == Fallback then {
        if f.rank > rows[i].maxrank then rows[i].maxrank = f.rank
        var edge = Edge { 0, f.id, f.parent, f.name, f.rank, g.edit.stamp, f.origin }
        addedge edges places[i].first edge work
      }
      if f.op == Fallback || covered groups removals f.id j g.edit.stamp then continue
      places[i].live = true
      if later g.edit.stamp rows[i].direct then rows[i].direct = g.edit.stamp
      mergefields rows[i].fields f.fields
      candidate heads groups j f.id f.fields.body
    }
  }
  work.edges = edges.len
  if !parents rows edges places work then return false
  for j in 1..rows.len {
    if !places[j].live then continue
    var i = j
    for _ in 0..rows.len {
      if rows[i].parent == 0 then break
      i = rowof rows File { fs, rows[i].parent }
      if places[i].live then break
      places[i].live = true
    }
  }
  for i in 1..rows.len {
    if places[i].live then rows[rowof rows File { fs, rows[i].parent }].children = true
  }
  trim out
  for i in 0..rows.len {
    if !places[i].live then continue
    rows[i].active = rows[i].fields.alias.target.id > 0 && !rows[i].children
    push out rows[i]
  }
  names.assign out groups
  revisions = heads
  true
}

fn project fs int, groups view Group, facts view Fact, out ref buffer Row, revisions ref buffer Head, work ref Work -> bool = {
  var status = buffer Admission
  for _ in groups { push status Pending }
  work = Work { }
  admitted groups facts status work
  snapshot fs groups facts status out revisions work
}

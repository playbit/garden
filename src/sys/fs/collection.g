-- A project with branches is an ordinary filesystem, its catalogue, beside
-- one shared log of tree saves. Each branch is a catalogue file whose body
-- is a revision. Every project has Main, and a record without a trailer is
-- a save on it. GRDNFIL9 carries a GRDNFIL7 or GRDNFIL8 payload and says
-- in a trailer which branch it advances. One record therefore installs a
-- save and its branch's new revision together, or neither.
--
-- Both logs share the journal. A catalogue event sets this bit in its
-- serial, so that neither log can name the other's events as causes.
const CATALOG u64 = 0x4000000000000000

const TRAILER int = 24

global active bool

-- Is the root the catalogue? Otherwise it is Main, and no other view opens.
global whole bool

-- Branch zero is an edit of the catalogue itself. Parents name the entry
-- assignments this save replaces, and time dates the entry's new body. A
-- plain record has no trailer and stays as it is when it is stored again.
type Link = rec
  branch int,
  time int,
  parents slice std.fs.Token,
  plain bool

fn catalogued s resolver.Stamp -> bool = s.seq & CATALOG != 0

fn event stamp std.fs.Token, ctx slice resolver.Stamp, catalogue bool -> resolver.Edit = {
  var t = stamp
  if catalogue then t.serial = t.serial | CATALOG
  publication.event t ctx
}

fn contextof ready view resolver.Admission -> buffer resolver.Stamp = {
  var ctx = buffer resolver.Stamp
  for i in 0..ready.len {
    if ready[i] != resolver.Ready then continue
    let s = publication.groups[i].edit.stamp
    push ctx s
    var j = ctx.len - 1
    while j > 0 && resolver.later ctx[j - 1] s {
      ctx[j] = ctx[j - 1]
      j = j - 1
    }
    ctx[j] = s
  }
  ctx
}

fn admitted ctx slice resolver.Stamp -> views.Selection = {
  var ready = buffer publication.GROUPS resolver.Admission
  for i in 0..publication.groups.len {
    let stamp = publication.groups[i].edit.stamp
    var low = 0
    var high = ctx.len
    while low < high {
      let mid = (low + high) / 2
      if resolver.later stamp ctx[mid] then low = mid + 1 else high = mid
    }
    push ready (if low < ctx.len && resolver.same ctx[low] stamp then resolver.Ready else resolver.Pending)
  }
  ready
}

-- The entry's own history: every current assignment with its causes. The
-- rest of the catalogue, a rename included, stays concurrent with a save.
fn assignments heads view resolver.Head, branch int -> buffer resolver.Stamp = {
  var ready = views.pending publication.groups.len
  for h in heads { if h.id == branch then revision.mark h.group ready }
  contextof ready
}

fn within a view resolver.Admission, b view resolver.Admission -> bool = {
  for i in 0..a.len { if a[i] == resolver.Ready && b[i] != resolver.Ready then return false }
  true
}

-- Check the branch bodies among the effects of a catalogue edit, which is
-- the last group. A closed file takes no new fields. An entry's
-- revision can only grow: what replaces it contains every save it had. An
-- edit of the kind or the alias alone keeps the body it found. A branch
-- takes neither, and a file that has one can't become a branch. An edit can
-- remove one that arrived beside its body.
fn entries heads view resolver.Head, changes view resolver.Fact, c ref publication.Command, stamp resolver.Stamp -> std.fs.Status = {
  use std.fs
  let own = publication.groups.len - 1
  for n in 0..changes.len {
    let f = ref changes[n]
    if f.op == resolver.Delete && f.id == fs.MAIN then return fs.Invalid
    if f.op != resolver.Birth && f.op != resolver.Change then continue
    if revision.closedin f.id own then return fs.Invalid
    var old = views.pending publication.groups.len
    let was = f.op == resolver.Change && revision.markentry heads f.id old
    let given = resolver.same f.fields.kind.stamp stamp && f.fields.kind.bytes.len != 0 || resolver.same f.fields.alias.stamp stamp && f.fields.alias.target.id != 0
    if !resolver.same f.fields.body.stamp stamp then {
      if was && given then return fs.Invalid
      continue
    }
    var next = views.pending publication.groups.len
    var isbranch = false
    if let body = c.inlinebody then if revision.marked body then {
      if let tips = revision.parse body then {
        let status, reduced = revision.reduce tips
        if status != fs.Ok then return status
        if !blobs.same (revision.encode reduced) body then return fs.Invalid
        revision.recent = Some revision.Recent { stamp, try decode fs.BlobInfo f.fields.body.bytes, tips }
      } else return fs.Invalid
    }
    if let tips = revision.named f.fields.body then {
      isbranch = true
      for t in tips { revision.mark (revision.slotof t) next }
    }
    let typed = f.fields.kind.bytes.len != 0 || f.fields.alias.target.id != 0
    if isbranch && (given || !was && typed) then return fs.Invalid
    if f.op == resolver.Birth then continue
    if was then {
      if !isbranch then return fs.Invalid
      if !within old next then return fs.Conflict
    }
  }
  return fs.Ok
}

-- The save's branch now selects exactly this save and what it follows.
fn advance base view resolver.Row, ctx slice resolver.Stamp, c ref publication.Command, saved ref Saved -> bool = {
  let id = c.link.branch
  let i = resolver.rowof base (publication.file id)
  if i < 0 || base[i].fields.body.bytes.len != 64 then return false
  var tips = buffer revision.TIPS std.fs.Token
  push tips c.stamp
  saved.entry = revision.describe tips (load int base[i].fields.body.bytes 16) c.link.time
  saved.entryblob = sha256 saved.entry
  var e = event c.stamp ctx true
  revision.recent = Some revision.Recent { e.stamp, saved.entry, tips }
  var changes = buffer resolver.Fact
  var fields = base[i].fields
  fields.body = resolver.Value { e.stamp, saved.entry }
  push changes resolver.Fact { op = resolver.Change, id = id, fields = fields }
  resolver.receive publication.groups publication.facts e changes && resolver.validbase base changes e
}

-- A refused edit leaves the logs as they were. It appends at most two
-- groups, whose facts come last.
fn retract groups int, facts int = {
  if publication.groups.len != groups then {
    var kept = buffer resolver.Group
    for i in 0..groups { push kept publication.groups[i] }
    publication.groups = kept
  }
  if publication.facts.len != facts then {
    var kept = buffer resolver.Fact
    for i in 0..facts { push kept publication.facts[i] }
    publication.facts = kept
  }
}

-- GRDNFIL7 names every save it follows and GRDNFIL8 only the last ones.
fn everydep ctx slice resolver.Stamp, c ref publication.Command -> buffer std.fs.Token = {
  if let _ = c.inlinebody then return compact.parents ctx
  var deps = buffer std.fs.Token
  for i in 0..ctx.len { push deps (publication.token ctx[ctx.len - 1 - i]) }
  deps
}

-- Check one edit against what its author saw: the rows and assignments of
-- the tree or catalogue, and for a save also the catalogue as far as its
-- branch's entry goes. Append its events.
fn accept base view resolver.Row, seen view resolver.Head, entry view resolver.Row, ctx slice resolver.Stamp, entryctx slice resolver.Stamp, c ref publication.Command, saved ref Saved -> std.fs.Status = {
  use std.fs
  let branch = c.link.branch
  if c.stamp.serial == 0 || c.stamp.serial > u64 GENERATIONS || saved.request.client == 0 || saved.request.number == 0 then return fs.Damaged
  for past in history { if fs.same past.stamp c.stamp then return fs.Damaged }
  if history.len == GENERATIONS then return fs.Full
  saved.stamp = c.stamp
  saved.branch = branch
  c.deps = if c.link.plain then everydep ctx c else compact.parents ctx
  var e = event c.stamp ctx (branch == 0)
  var changes = buffer resolver.Fact
  if !publication.effects base e c saved changes then return fs.Damaged
  if changes.len == 0 then return fs.Ok
  let groups = publication.groups.len
  let facts = publication.facts.len
  if !resolver.receive publication.groups publication.facts e changes || !resolver.validbase base changes e || branch != 0 && !advance entry entryctx c saved then {
    retract groups facts
    return fs.Damaged
  }
  if branch != 0 then return fs.Ok
  let checked = entries seen changes c e.stamp
  if checked != fs.Ok then retract groups facts
  checked
}

-- Store the record, once this instance can read all that it names. A save that
-- changed nothing adds no group and shows nothing, so it needs no contents.
-- Only a close can be written without the reserve. A refused write sweeps,
-- which leaves the groups from this one on.
fn record c ref publication.Command, saved ref Saved, groups int, sync bool -> std.fs.Status = {
  if publication.groups.len > groups && peer.lacking c then return std.fs.Unavailable
  retention.writing = groups + 1
  retention.closing = c.link.branch == 0 && saved.op == std.fs.DELETE
  let room = if retention.closing then 0 else retention.reserve ()
  let r = if room < 0 then status (blobs.failure room) else group_wire.install c saved (buffer resolver.Stamp) sync
  retention.writing = 0
  retention.closing = false
  r
}

-- Does the store have what these new bodies select? A peer's record can name
-- saves that this device has swept. The peer has them (peer.incomplete).
fn selectable changes view resolver.Fact, stamp resolver.Stamp -> bool = {
  var next = views.Groups { }
  for i in 0..changes.len {
    let f = ref changes[i]
    if !resolver.same f.fields.body.stamp stamp then continue
    if let tips = revision.named f.fields.body then retention.hold tips next
  }
  retention.intact next
}

-- The earlier saves that an edit newly brings into an open branch. What the
-- branch had before is no news, and neither is anything on Main, which never
-- closes. The rest includes what an entry had that this edit deletes, since
-- another can take its place. A closed branch has no heads left.
fn joined heads view resolver.Head, changes view resolver.Fact, branch int, groups int -> views.Groups = {
  var before = views.pending publication.groups.len
  var after = views.pending publication.groups.len
  let _ = revision.markentry projection.currentheads std.fs.MAIN before
  for i in 0..(if branch != 0 then 1 else changes.len) {
    let id = if branch != 0 then branch else changes[i].id
    if branch != 0 || changes[i].op != resolver.Delete then {
      let _ = revision.markentry projection.currentheads id before
    }
    let _ = revision.markentry heads id after
  }
  for i in 0..after.len {
    if i >= groups || before[i] == resolver.Ready then after[i] = resolver.Pending
  }
  views.packed after
}

-- Does this edit change what Main shows? Main never closes, so nobody can
-- have given up what it needs.
fn onmain changes view resolver.Fact, branch int -> bool = {
  if branch != 0 then return branch == std.fs.MAIN
  for i in 0..changes.len { if changes[i].id == std.fs.MAIN then return true }
  false
}

-- Could these saves have more files than fit?
fn crowded selected ref views.Selection -> bool = {
  var births = 1
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    if selected[i] != resolver.Ready || catalogued g.edit.stamp then continue
    for f in publication.facts[g.start..g.start + g.count] {
      if f.op == resolver.Birth then births = births + 1
    }
  }
  births > tree.FILES
}

-- Does a view have room for the files of these saves when no other is open?
fn fits selected ref views.Selection -> bool = {
  if !crowded selected then return true
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  views.project publication.groups.len selected rows heads && rows.len <= tree.FILES
}

-- Project the accepted events, write the record and install every open view
-- that they change. Every projection and limit is settled before the record
-- is written, and nothing suspends. A local author saw all that its view
-- shows, so that view also gives the new files their revisions. A save
-- changes one view, and an edit of the catalogue seldom several.
-- Only a closed branch gives contents up, so where some are gone the close is
-- on its way. A save there would be late without all that it follows, and is
-- refused.
fn settle c ref publication.Command, saved ref Saved, groups int, own bool, writing bool, sync bool -> std.fs.Status = {
  use std.fs
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  var viewrows = buffer resolver.Row
  var viewheads = buffer resolver.Head
  let count = publication.groups.len
  let changes = publication.groups[groups].count
  if !views.project count (views.mounted count) rows heads then return fs.Damaged
  let entries, moves = projection.need 0 rows
  let room, _ = tree.spare 0
  if entries > room then return fs.Full
  var fits = views.Groups { }
  let start = publication.groups[groups].start
  for i in start..publication.facts.len {
    let branch = if c.link.branch != 0 then c.link.branch else publication.facts[i].id
    var selected = views.pending count
    if revision.markentry heads branch selected && crowded selected then {
      var shown = views.packed selected
      if views.alike shown fits then continue
      fits = shown
      if !views.project count selected viewrows viewheads then return fs.Damaged
      if viewrows.len > tree.FILES then return fs.Full
    }
    if c.link.branch != 0 then break
  }
  var ready = views.pending count
  var births = 0
  var bindings = moves
  var last = 0
  for view in 1..views.VIEWS {
    if !views.moved view rows heads ready then continue
    if !views.project count ready viewrows viewheads then return fs.Damaged
    let nodes, links = projection.need view viewrows
    births = births + nodes
    bindings = bindings + links
    last = view
  }
  let nodes, links = tree.spare 1
  if births > nodes || bindings > links || changes > projection.WITNESSES - projection.witnesses.len then return fs.Full
  if own && c.link.branch == 0 && !selectable publication.facts[start..start + changes] publication.groups[groups].edit.stamp then return fs.Missing
  if own && c.link.branch != 0 && c.link.branch != fs.MAIN && !retention.intact views.slots[c.view].shown then return fs.Missing
  if !own && writing then {
    var next = joined heads publication.facts[start..start + changes] c.link.branch groups
    if peer.incomplete next then return fs.Unavailable
    if peer.forgone && onmain publication.facts[start..start + changes] c.link.branch then return fs.Damaged
  }
  if writing then {
    let r = record c saved groups sync
    if r != fs.Ok then return r
    retention.set retention.whole groups (own || !peer.forgone)
  }
  if !own then remember groups c saved.op else if c.link.branch == 0 then projection.remember publication.facts[start..start + changes] rows heads c saved.op else {
    assert last == c.view
    projection.remember publication.facts[start..start + changes] viewrows viewheads c saved.op
  }
  for i in start..start + changes {
    let id = publication.facts[i].id
    if publication.facts[i].op == resolver.Birth && nextid >= 2 && id >= nextid && id <= lastid then nextid = if id == 9223372036854775807 then 0 else id + 1
  }
  let gen = history.len + 1
  projection.installview 0 publication.rows projection.currentheads rows heads count gen
  for i in 0..last {
    let view = last - i
    if !views.moved view rows heads ready then continue
    if i != 0 then assert views.project count ready viewrows viewheads
    views.show view
    projection.installview view views.rows views.heads viewrows viewheads count gen
    views.rows = viewrows
    views.heads = viewheads
    let slot = ref views.slots[view]
    slot.shown = views.packed ready
    for j in 0..slot.seen.bits.len { slot.seen.bits[j] = slot.seen.bits[j] | slot.shown.bits[j] }
  }
  publication.rows = rows
  projection.currentheads = heads
  push history (copy saved)
  changed ()
  fs.Ok
}

-- A remote author's files keep the revisions that author was told.
fn remember group int, c ref publication.Command, op int = {
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  let start = publication.groups[group].start
  var ready = views.pending publication.groups.len
  revision.mark group ready
  assert views.project publication.groups.len ready rows heads
  projection.remember publication.facts[start..start + publication.groups[group].count] rows heads c op
}

fn commit status std.fs.Status, c ref publication.Command, saved ref Saved, groups int, facts int, own bool, writing bool, sync bool -> std.fs.Status = {
  use std.fs
  if status != fs.Ok then return status
  if history.len == 0 then older = c.link.plain
  if publication.groups.len == groups then {
    if writing then {
      let r = record c saved groups sync
      if r != fs.Ok then return r
    }
    push history (copy saved)
    if writing then changed ()
    return fs.Ok
  }
  let result = settle c saved groups own writing sync
  if result != fs.Ok then retract groups facts
  result
}

fn local c ref publication.Command, saved ref Saved, sync bool -> std.fs.Status = {
  let groups = publication.groups.len
  let facts = publication.facts.len
  revision.recent = None
  let status = acceptlocal c saved
  let result = commit status c saved groups facts true true sync
  revision.recent = None
  if result == std.fs.Ok && c.link.branch == 0 then { let _ = retention.reserve () }
  result
}

-- The project's first record is from before projects had Main, so the disk
-- can have a local branch from then (GRDNBRN1), which shares its files.
global older bool

fn plain f ref resolver.Fields -> bool = resolver.same f.kind.stamp { } && resolver.same f.alias.stamp { }

-- An entry can carry a kind from a concurrent edit that no save on the
-- branch follows. Its causes then show the entry without it, as a peer
-- will see it.
fn acceptlocal c ref publication.Command, saved ref Saved -> std.fs.Status = {
  use std.fs
  let count = publication.groups.len
  let branch = if c.view == 0 then 0 else views.slots[c.view].branch
  if c.view != 0 && branch == 0 then return fs.Denied
  if receiptin branch saved.grant saved.request != 0 then return fs.Damaged
  if c.view == 0 then {
    let ctx = contextof (views.mounted count)
    return accept publication.rows projection.currentheads publication.rows ctx ctx c saved
  }
  if !views.standing branch then return fs.Missing
  views.show c.view
  let entryctx = assignments projection.currentheads branch
  c.link = Link { branch = branch, time = walltime (), parents = compact.parents entryctx }
  let ctx = contextof (views.selection c.view count)
  let i = resolver.rowof publication.rows (publication.file branch)
  if i >= 0 && plain publication.rows[i].fields then {
    return accept views.rows views.heads publication.rows ctx entryctx c saved
  }
  var entry = buffer resolver.Row
  var heads = buffer resolver.Head
  if !views.project count (admitted entryctx) entry heads then return fs.Damaged
  return accept views.rows views.heads entry ctx entryctx c saved
}

-- A record from the journal or a peer. The branch must have selected what
-- the save follows, and nothing else, when its author saved.
fn admit ctx slice resolver.Stamp, entryctx slice resolver.Stamp, c ref publication.Command, saved ref Saved, writing bool -> std.fs.Status = {
  let groups = publication.groups.len
  let facts = publication.facts.len
  revision.recent = None
  let status = acceptremote ctx entryctx c saved
  let result = commit status c saved groups facts false writing false
  revision.recent = None
  result
}

fn acceptremote ctx slice resolver.Stamp, entryctx slice resolver.Stamp, c ref publication.Command, saved ref Saved -> std.fs.Status = {
  use std.fs
  let count = publication.groups.len
  let branch = c.link.branch
  for s in ctx { if catalogued s != (branch == 0) then return fs.Damaged }
  for s in entryctx { if !catalogued s then return fs.Damaged }
  let seen = admitted ctx
  var entry = buffer resolver.Row
  var heads = buffer resolver.Head
  if branch != 0 then {
    if !views.project count (admitted entryctx) entry heads then return fs.Damaged
    var selected = views.pending count
    if !revision.markentry heads branch selected || !within selected seen || !within seen selected then return fs.Damaged
    if (assignments heads branch).len != entryctx.len then return fs.Damaged
  }
  var base = buffer resolver.Row
  if !views.project count seen base heads || !group_wire.replaces c base heads then return fs.Damaged
  return accept base heads entry ctx entryctx c saved
}

-- Every project has Main. Its birth is not stored: all replicas know the same
-- event, which selects no saves. No record has serial zero. It is the first
-- group, before any record, so a record replays just as it was admitted.
fn begin = {
  use std.fs
  let d = revision.describe (buffer revision.TIPS fs.Token) 0 0
  unsaved = blobs.Pin { sha256 d, d, false }
  let e = event fs.Token { try decode fs.Epoch filesystem, 0 } (buffer resolver.Stamp) true
  var changes = buffer resolver.Fact
  push changes resolver.Fact { op = resolver.Birth, id = fs.MAIN, fields = resolver.Fields { body = resolver.Value { e.stamp, d } }, parent = 1, name = "Main", rank = 1, origin = e.stamp }
  assert publication.groups.len == 0 && resolver.receive publication.groups publication.facts e changes
  active = true
  views.remount ()
}

-- Main's body until its first save.
global unsaved blobs.Pin

-- The catalogue events that a plain save on Main follows: the assignments
-- made by the saves it follows, each in the slot after its save. A save of
-- another branch among those is not on Main, and admission then finds that
-- Main does not select what it needs.
fn mainctx ctx slice resolver.Stamp -> buffer resolver.Stamp = {
  let seen = admitted ctx
  var ready = views.pending publication.groups.len
  ready[0] = resolver.Ready
  for i in 1..seen.len {
    if seen[i - 1] == resolver.Ready && !catalogued publication.groups[i - 1].edit.stamp then ready[i] = resolver.Ready
  }
  contextof ready
}

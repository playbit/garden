-- A project with branches is an ordinary filesystem, its catalogue, beside
-- one shared log of tree saves. Each branch is a catalogue file whose body
-- is a revision. GRDNFIL9 carries a GRDNFIL7 or GRDNFIL8 payload and says
-- in a trailer which branch it advances. One record therefore installs a
-- save and its branch's new revision together, or neither.
--
-- Both logs share the journal. A catalogue event sets this bit in its
-- serial, so that neither log can name the other's events as causes.
const CATALOG u64 = 0x4000000000000000

const TRAILER int = 24

global active bool

-- Branch zero is an edit of the catalogue itself. Parents name the entry
-- assignments this save replaces, and time dates the entry's new body.
type Link = rec branch int, time int, parents slice std.fs.Token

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
    push ready (if resolver.includes ctx publication.groups[i].edit.stamp then resolver.Ready else resolver.Pending)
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

-- Check the branch bodies among a catalogue edit's effects. An entry's
-- revision can only grow: what replaces it contains every save it had. An
-- edit of the kind or the alias alone keeps the body it found. A branch
-- takes neither, and a file that has one can't become a branch. An edit can
-- remove one that arrived beside its body.
fn entries heads view resolver.Head, changes view resolver.Fact, c ref publication.Command, stamp resolver.Stamp -> std.fs.Status = {
  use std.fs
  for f in changes {
    if f.op != resolver.Birth && f.op != resolver.Change then continue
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
        revision.recent = Some revision.Recent { try decode fs.BlobInfo f.fields.body.bytes, tips }
      } else return fs.Invalid
    }
    if let tips = revision.named f.fields.body.bytes then {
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

-- Check one edit against what its author saw: the rows and assignments of
-- the tree or catalogue, and for a save also the catalogue as far as its
-- branch's entry goes. Append its events.
fn accept base view resolver.Row, seen view resolver.Head, entry view resolver.Row, ctx slice resolver.Stamp, entryctx slice resolver.Stamp, c ref publication.Command, saved ref Saved -> std.fs.Status = {
  use std.fs
  let branch = c.link.branch
  if c.stamp.serial == 0 || c.stamp.serial > u64 GENERATIONS || saved.request.client == 0 || saved.request.number == 0 || receiptin branch saved.grant saved.request != 0 then return fs.Damaged
  for past in history { if fs.same past.stamp c.stamp then return fs.Damaged }
  if history.len == GENERATIONS then return fs.Full
  saved.stamp = c.stamp
  saved.branch = branch
  c.deps = compact.parents ctx
  var e = event c.stamp ctx (branch == 0)
  var changes = buffer resolver.Fact
  if !publication.effects base e c saved changes then return fs.Damaged
  if branch == 0 then {
    let checked = entries seen changes c e.stamp
    if checked != fs.Ok then return checked
  }
  if changes.len == 0 then return fs.Ok
  let groups = publication.groups.len
  let facts = publication.facts.len
  if !resolver.receive publication.groups publication.facts e changes || !resolver.validbase base changes e || branch != 0 && !advance entry entryctx c saved then {
    retract groups facts
    return fs.Damaged
  }
  return fs.Ok
}

-- Only a close can be written without the reserve. A refused write sweeps,
-- which leaves the groups from this one on.
fn record c ref publication.Command, saved ref Saved, groups int, sync bool -> std.fs.Status = {
  if peer.lacking c then return std.fs.Unavailable
  retention.writing = groups + 1
  retention.closing = c.link.branch == 0 && saved.op == std.fs.DELETE
  let room = if retention.closing then 0 else retention.reserve ()
  let r = if room < 0 then status (blobs.failure room) else group_wire.install c saved (buffer resolver.Stamp) sync
  retention.writing = 0
  retention.closing = false
  r
}

-- Does the store have what these new bodies select? A peer's record can name
-- saves that this device has swept, but no session here can bring them back.
fn selectable changes view resolver.Fact, stamp resolver.Stamp -> bool = {
  var next = views.Groups { }
  for f in changes {
    if !resolver.same f.fields.body.stamp stamp then continue
    if let tips = revision.named f.fields.body.bytes then retention.hold tips next
  }
  retention.intact next
}

-- Project the accepted events, write the record and install every open view
-- that they change. Every projection and limit is settled before the record
-- is written, and nothing suspends. A local author saw all that its view
-- shows, so that view also gives the new files their revisions. A save
-- changes one view, and an edit of the catalogue seldom several.
fn settle c ref publication.Command, saved ref Saved, groups int, own bool, writing bool, sync bool -> std.fs.Status = {
  use std.fs
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  var viewrows = buffer resolver.Row
  var viewheads = buffer resolver.Head
  let count = publication.groups.len
  let changes = publication.groups[groups].count
  if !views.project count (views.mounted count) rows heads then return fs.Damaged
  var births, bindings = projection.need 0 rows
  var ready = views.pending count
  var last = 0
  for view in 1..views.VIEWS {
    if !views.moved view rows heads ready then continue
    if !views.project count ready viewrows viewheads then return fs.Damaged
    let nodes, links = projection.need view viewrows
    births = births + nodes
    bindings = bindings + links
    last = view
  }
  let nodes, links = tree.spare ()
  if births > nodes || bindings > links || changes > projection.WITNESSES - projection.witnesses.len then return fs.Full
  let start = publication.groups[groups].start
  if own && c.link.branch == 0 && !selectable publication.facts[start..start + changes] publication.groups[groups].edit.stamp then return fs.Missing
  if writing then {
    let r = record c saved groups sync
    if r != fs.Ok then return r
  }
  if !own then remember groups c saved.op else if c.link.branch == 0 then projection.remember publication.facts[start..start + changes] rows heads c saved.op else {
    assert last == c.view
    projection.remember publication.facts[start..start + changes] viewrows viewheads c saved.op
  }
  for f in publication.facts[start..start + changes] {
    if f.op == resolver.Birth && nextid >= 2 && f.id >= nextid && f.id <= lastid then nextid = if f.id == 9223372036854775807 then 0 else f.id + 1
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
  let g = publication.groups[group]
  var ready = views.pending publication.groups.len
  revision.mark group ready
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  assert views.project publication.groups.len ready rows heads
  projection.remember publication.facts[g.start..g.start + g.count] rows heads c op
}

fn commit status std.fs.Status, c ref publication.Command, saved ref Saved, groups int, facts int, own bool, writing bool, sync bool -> std.fs.Status = {
  use std.fs
  if status != fs.Ok then return status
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

fn plain f ref resolver.Fields -> bool = resolver.same f.kind.stamp { } && resolver.same f.alias.stamp { }

-- An entry can carry a kind from a concurrent edit that no save on the
-- branch follows. Its causes then show the entry without it, as a peer
-- will see it.
fn acceptlocal c ref publication.Command, saved ref Saved -> std.fs.Status = {
  let count = publication.groups.len
  if c.view == 0 then {
    let ctx = contextof (views.mounted count)
    return accept publication.rows projection.currentheads publication.rows ctx ctx c saved
  }
  let branch = views.slots[c.view].branch
  if branch == 0 then return std.fs.Denied
  if !views.standing branch then return std.fs.Missing
  views.show c.view
  let entryctx = assignments projection.currentheads branch
  c.link = Link { branch, walltime (), compact.parents entryctx }
  let ctx = contextof (views.selection c.view count)
  let i = resolver.rowof publication.rows (publication.file branch)
  if i >= 0 && plain publication.rows[i].fields then {
    return accept views.rows views.heads publication.rows ctx entryctx c saved
  }
  var entry = buffer resolver.Row
  var heads = buffer resolver.Head
  if !views.project count (admitted entryctx) entry heads then return std.fs.Damaged
  return accept views.rows views.heads entry ctx entryctx c saved
}

-- A record from the journal or a peer. The branch must have selected what
-- the save follows, and nothing else, when its author saved.
fn admit ctx slice resolver.Stamp, entryctx slice resolver.Stamp, c ref publication.Command, saved ref Saved, writing bool -> std.fs.Status = {
  let groups = publication.groups.len
  let facts = publication.facts.len
  revision.recent = None
  let status = acceptremote ctx entryctx c saved
  let result = commit status c saved groups facts false writing writing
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

-- The first catalogue event turns a plain project into a collection. Its
-- entry must select every save the project has, or some would be on no
-- branch. Their receipts move to that branch with them. Only the owner's
-- mount does this to a project with saves: a peer's record can make
-- branches of an empty one.
fn begin body str, receiving bool -> std.fs.Status = {
  use std.fs
  if active then return fs.Ok
  if receiving && history.len != 0 then return fs.Denied
  let status, tips = everything ()
  if status != fs.Ok then return status
  if !blobs.same (revision.encode tips) body then return fs.Denied
  active = true
  views.remount ()
  fs.Ok
}

fn adopt branch int = { for i in 0..history.len - 1 { history[i].branch = branch } }

fn abandon = {
  active = false
  let _ = retention.spend ()
  views.remount ()
}

fn everything -> std.fs.Status, revision.Tips = {
  var tokens = buffer std.fs.Token
  for g in publication.groups { push tokens (publication.token g.edit.stamp) }
  let status, tips = revision.reduce tokens
  return status, tips
}

-- Give a new or a plain project its first branch, durably. The branch's
-- files must fit in the tree beside the catalogue's root and its entry.
fn found name str -> std.fs.Status = {
  use std.fs
  if active then return fs.Ok
  if history.len == GENERATIONS || nextid < 2 || nextid > lastid || publication.rows.len + 2 > tree.NODES then return fs.Full
  let status, tips = everything ()
  if status != fs.Ok then return status
  let bytes = revision.encode tips
  var body = buffer compact.LIMIT byte
  for b in bytes { push body b }
  let now = walltime ()
  let started = begin bytes false
  if started != fs.Ok then return started
  let d = revision.describe tips now now
  let id = nextid
  var info = fs.FileInfo { filesystem = filesystem, file = id, blob = sha256 d, descriptor = d }
  info.revision = fs.Token { epoch, u64 (history.len + 1) }
  var saved = Saved { info = info, grant = 1, request = fs.RequestId { load u64 "GRDNFIL9" 0, 1 } }
  var c = publication.closecmd 0 0 name id archive.BODY saved
  c.inlinebody = Some body
  let result = local c saved true
  if result == fs.Ok then adopt id else abandon ()
  result
}

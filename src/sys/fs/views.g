-- Each open view projects one selection of the journal's groups. View zero
-- is the mounted filesystem: a whole plain project, or a collection's
-- catalogue. The others show one branch's or one exact revision's files.
-- Sessions on the same view share it, and the last to leave gives it back.
-- Files that were opened earlier can read what a branch showed then, so
-- `seen` keeps it when a branch comes back with fewer saves.
type View = rec
  branch int,
  digest std.fs.Digest,
  shown Groups,
  seen Groups,
  root int,
  sessions int

-- One bit for each of the journal's groups.
type Groups = rec bits arr group_wire.WORDS u64

const VIEWS int = SESSIONS + 1

global slots arr VIEWS View

-- The view that `projection.otherrows` and `otherheads` show, or zero.
-- Alternating between two branches projects again. View zero always keeps
-- its own.
global cached int

type Selection = buffer publication.GROUPS resolver.Admission

fn pending count int -> Selection = {
  var ready = buffer publication.GROUPS resolver.Admission
  for _ in 0..count { push ready resolver.Pending }
  ready
}

fn project count int, ready view resolver.Admission, out ref buffer resolver.Row, assignments ref buffer resolver.Head -> bool = {
  var work = resolver.Work { }
  resolver.snapshot 1 publication.groups[0..count] publication.facts ready out assignments (ref work)
}

fn mounted count int -> Selection = {
  var ready = buffer publication.GROUPS resolver.Admission
  for i in 0..count {
    push ready (if !collection.active || collection.catalogued publication.groups[i].edit.stamp then resolver.Ready else resolver.Pending)
  }
  ready
}

fn packed ready view resolver.Admission -> Groups = {
  var g = Groups { }
  for i in 0..ready.len {
    if ready[i] == resolver.Ready then g.bits[i / 64] = g.bits[i / 64] | u64 1 << u64 (i % 64)
  }
  g
}

fn alike a ref Groups, b ref Groups -> bool = {
  for i in 0..a.bits.len { if a.bits[i] != b.bits[i] then return false }
  true
}

-- The groups whose files the view has now. A closed branch keeps those its
-- open sessions last saw.
fn installed view int -> Selection = {
  let count = publication.groups.len
  if view == 0 then return mounted count
  var ready = pending count
  let g = ref slots[view].shown
  for i in 0..count {
    if g.bits[i / 64] & u64 1 << u64 (i % 64) != 0 then ready[i] = resolver.Ready
  }
  ready
}

-- What the view showed when the journal had just its first count groups.
fn selection view int, count int -> Selection = {
  let v = ref slots[view]
  if view == 0 then return mounted count
  if v.branch == 0 || count == publication.groups.len then return installed view
  var ready = pending count
  var before = buffer resolver.Row
  var assignments = buffer resolver.Head
  assert project count (mounted count) before assignments
  assert revision.markentry assignments v.branch ready
  ready
}

-- Does the catalogue have this branch now? Concurrent edits can leave its
-- file in place without a revision, or with an ordinary body beside one.
fn standing branch int -> bool = {
  if tree.live (tree.byid branch) != std.fs.Ok then return false
  var ready = pending publication.groups.len
  revision.markentry projection.currentheads branch ready
}

-- Will these catalogue rows change what an open branch view shows? Any edit
-- can do that: a rename or a close that saw little of a branch leaves its
-- entry with fewer saves, or brings it back.
fn moved view int, catalogue view resolver.Row, assignments view resolver.Head, ready ref Selection -> bool = {
  let v = ref slots[view]
  ready = pending publication.groups.len
  if v.sessions == 0 || v.branch == 0 || resolver.rowof catalogue (publication.file v.branch) < 0 then return false
  if !revision.markentry assignments v.branch ready then return false
  var next = packed ready
  !alike next v.shown
}

fn show view int = {
  if cached == view then return
  let ready = installed view
  assert project ready.len ready projection.otherrows projection.otherheads
  cached = view
}

fn rootrow -> buffer resolver.Row = {
  var base = buffer resolver.Row
  push base resolver.Row { file = publication.file 1 }
  base
}

-- Zero names the mounted root, a File ID, one and 16 zero bytes a branch,
-- and any other digest an exact revision, which nothing can change.
fn open asked std.fs.Digest, access std.fs.Access -> std.fs.Status, int = {
  use std.fs
  var name = asked
  let root = blobs.same name (arr 32 byte)
  if collection.active && !collection.whole then {
    if !root then return fs.Denied, -1
    name = fs.branchview fs.MAIN
  } else if root then {
    slots[0].sessions = slots[0].sessions + 1
    return fs.Ok, 0
  }
  if !collection.active then return fs.Invalid, -1
  let count = publication.groups.len
  var next = View { digest = name, sessions = 1 }
  var ready = pending count
  if load int name 8 == 1 && blobs.same name[16..32] (arr 16 byte) then {
    next.branch = load int name 0
    if tree.live (tree.byid next.branch) != fs.Ok then return fs.Missing, -1
    if !revision.markentry projection.currentheads next.branch ready then return fs.Invalid, -1
  } else {
    if access != fs.ReadOnly then return fs.Denied, -1
    if let tips = revision.find name then {
      for t in tips { revision.mark (revision.slotof t) ready }
    } else return fs.Missing, -1
  }
  next.shown = packed ready
  next.seen = next.shown
  if next.branch == 0 && !retention.intact next.shown then return fs.Missing, -1
  var slot = -1
  for i in 1..VIEWS {
    if slots[i].sessions == 0 then slot = i else if blobs.same slots[i].digest name then {
      slots[i].sessions = slots[i].sessions + 1
      return fs.Ok, i
    }
  }
  assert slot > 0
  cached = 0
  if !project count ready projection.otherrows projection.otherheads then return fs.Damaged, -1
  let nodes, bindings = tree.spare 1
  if projection.otherrows.len > nodes || projection.otherrows.len > bindings then return fs.Full, -1
  next.root = tree.addnode slot 1
  slots[slot] = next
  projection.installview slot (rootrow ()) (buffer resolver.Head) projection.otherrows projection.otherheads count history.len
  cached = slot
  return fs.Ok, slot
}

fn close view int = {
  slots[view].sessions = slots[view].sessions - 1
  if view == 0 || slots[view].sessions != 0 then return
  drop view
  slots[view] = View { }
}

-- Slots return lowest first, so that view zero's root keeps slot zero.
fn drop view int = {
  for i in 0..tree.nodes.len {
    let node = tree.nodes.len - 1 - i
    if tree.nodes[node].id == 0 || tree.nodes[node].view != view then continue
    backlinks.set (ref backlinks.bodies) node None
    backlinks.set (ref backlinks.inverse) node None
    projection.dropversions node
    tree.dropnode node
  }
  if cached == view then cached = 0
}

-- Mount view zero again, now as the catalogue.
fn remount = {
  drop 0
  publication.rows = rootrow ()
  projection.currentheads = buffer resolver.Head
  assert tree.addnode 0 1 == 0
  let ready = selection 0 publication.groups.len
  var next = buffer resolver.Row
  var assignments = buffer resolver.Head
  assert project publication.groups.len ready next assignments
  projection.installview 0 publication.rows projection.currentheads next assignments publication.groups.len history.len
  publication.rows = next
  projection.currentheads = assignments
}

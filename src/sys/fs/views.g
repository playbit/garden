-- Each open view projects one selection of the journal's groups. View zero
-- is the mounted filesystem: a whole plain project, or a collection's
-- catalogue. The others show one branch's or one exact revision's files.
-- Sessions on the same view share it, and the last to leave gives it back.
type View = rec
  branch int,
  digest std.fs.Digest,
  tips revision.Tips,
  root int,
  count int,
  sessions int

const VIEWS int = SESSIONS + 1

global slots arr VIEWS View

-- The complete projection of the view last used. Alternating between two
-- branches projects again. View zero always keeps its own.
global rows buffer resolver.Row

global heads buffer resolver.Head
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

-- Which of the first count groups a view shows.
fn selection view int, count int -> Selection = {
  if view == 0 then return mounted count
  var ready = pending count
  let v = ref slots[view]
  if v.branch == 0 then {
    for t in v.tips { revision.mark (revision.slotof t) ready }
    return ready
  }
  if count == publication.groups.len then {
    assert revision.markentry projection.currentheads v.branch ready
    return ready
  }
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

-- How much of the journal a view shows. A closed branch keeps the selection
-- its open sessions last saw.
fn extent view int -> int = {
  let v = ref slots[view]
  if v.branch == 0 || standing v.branch then publication.groups.len else v.count
}

fn show view int = {
  if cached == view then return
  let count = extent view
  let ready = selection view count
  assert project count ready rows heads
  cached = view
}

fn find branch int -> int = {
  if branch != 0 then for i in 1..VIEWS {
    if slots[i].sessions != 0 && slots[i].branch == branch then return i
  }
  0
}

fn rootrow -> buffer resolver.Row = {
  var base = buffer resolver.Row
  push base resolver.Row { file = publication.file 1 }
  base
}

-- Zero names the mounted filesystem, a File ID, one and 16 zero bytes a
-- branch, and any other digest an exact revision, which nothing can change.
fn open name std.fs.Digest, access std.fs.Access -> std.fs.Status, int = {
  use std.fs
  if blobs.same name (arr 32 byte) then {
    slots[0].sessions = slots[0].sessions + 1
    return fs.Ok, 0
  }
  if !collection.active then return fs.Invalid, -1
  var next = View { digest = name, count = publication.groups.len, sessions = 1 }
  var ready = pending next.count
  if load int name 8 == 1 && blobs.same name[16..32] (arr 16 byte) then {
    next.branch = load int name 0
    if tree.live (tree.byid next.branch) != fs.Ok then return fs.Missing, -1
    if !revision.markentry projection.currentheads next.branch ready then return fs.Invalid, -1
  } else {
    if access != fs.ReadOnly then return fs.Denied, -1
    if let tips = revision.find name then next.tips = tips else return fs.Missing, -1
    for t in next.tips { revision.mark (revision.slotof t) ready }
    var wanted = retention.Kept { }
    retention.hold next.tips wanted
    if !retention.intact wanted then return fs.Missing, -1
  }
  var slot = -1
  for i in 1..VIEWS {
    if slots[i].sessions == 0 then slot = i else if blobs.same slots[i].digest name then {
      slots[i].sessions = slots[i].sessions + 1
      return fs.Ok, i
    }
  }
  assert slot > 0
  cached = 0
  if !project next.count ready rows heads then return fs.Damaged, -1
  let nodes, bindings = tree.spare ()
  if rows.len > nodes || rows.len > bindings then return fs.Full, -1
  next.root = tree.addnode slot 1
  slots[slot] = next
  projection.installview slot (rootrow ()) (buffer resolver.Head) rows heads next.count history.len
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

-- Mount view zero again after the journal has become a collection, or has
-- failed to. No session is open on it.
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

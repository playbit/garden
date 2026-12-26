-- Step 7, after verification: digest labels stand for authenticated statements
-- and membership heads. A slot addresses an immutable group in the author's log.
type Keys = buffer 12 sys.fs.epochs.Key

type Save = rec
  slot int,
  epoch std.fs.Digest,
  key sys.fs.epochs.Key,
  deps Keys

type Close = rec head std.fs.Digest, members Keys
type Input = enum Saved save Save | Closed close Close

fn genesis -> std.fs.Digest = sha256 "Team epoch 1"
fn key slot int, statement str -> sys.fs.epochs.Key = sys.fs.epochs.Key { sys.fs.publication.token log[slot].edit.stamp, sha256 statement }
fn saved slot int, epoch std.fs.Digest, statement str, deps Keys -> Input = Saved { Save { slot, epoch, key slot statement, deps } }
fn samekey a sys.fs.epochs.Key, b sys.fs.epochs.Key -> bool = std.fs.same a.publication b.publication && sys.fs.resolver.equal a.digest b.digest

fn contains keys slice sys.fs.epochs.Key, key sys.fs.epochs.Key -> bool = {
  for k in keys { if samekey k key then return true }
  false
}

fn sameset a slice sys.fs.epochs.Key, b slice sys.fs.epochs.Key -> bool = {
  if a.len != b.len then return false
  for k in a { if !contains b k then return false }
  true
}

type Replica = rec close opt Close, saves buffer Save

fn receive r ref Replica, input Input = {
  match input {
    Closed close => r.close = Some close
    Saved s => { push r.saves s }
  }
}

-- The conditional revision's logical inputs. Keep them as values here so
-- the fixture can use the mounted resolver's row revision without prescribing
-- an encrypted mount's token encoding.
type Revision = rec membership std.fs.Digest, open Keys, selection std.fs.Token

fn matches a Revision, b Revision -> bool = sys.fs.resolver.equal a.membership b.membership && sameset a.open b.open && std.fs.same a.selection b.selection

type Projection = rec admitted Keys, revisions buffer 8 Revision

global bindings buffer sys.fs.resolver.index.Binding

-- Expand every delivered record, including duplicates. sys.fs owns the
-- decision about what may reach the resolver and when the close is complete.
fn attempt r ref Replica, selection ref sys.fs.epochs.Selection -> sys.fs.epochs.Outcome = {
  use sys.fs.epochs
  var saves = buffer epochs.Save
  for s in r.saves {
    let g = log[s.slot]
    push saves epochs.Save { s.epoch, s.key, s.deps, sys.fs.resolver.expanded log g, g.start, g.count }
  }
  var closes = buffer epochs.Close
  if let c = r.close then push closes epochs.Close { c.head, c.members }
  epochs.project 1 (genesis ()) closes saves facts true selection rows heads
}

fn project r ref Replica -> Projection = {
  use sys.fs
  var selected = fs.epochs.Selection { }
  assert attempt r selected == fs.epochs.Applied
  var result = Projection { }
  var open = buffer 12 fs.epochs.Key
  for k in selected.admitted { push result.admitted k }
  for k in selected.open { push open k }
  for i in 0..rows.len {
    let row = ref rows[i]
    let bodies = fs.projection.alternatives heads row.file.id
    push result.revisions Revision { selected.head, open, fs.projection.revision row bodies }
  }
  bindings = fs.resolver.index.rebuild rows
  result
}

fn equivalent a ref Replica, b ref Replica = {
  use sys.fs.resolver
  let left = project a
  var tree = rows
  var bodies = heads
  var index = bindings
  let right = project b
  agree tree bodies
  assert sameset left.admitted right.admitted
  for i in 0..bodies.len {
    assert heads[i].id == bodies[i].id && heads[i].group == bodies[i].group && resolver.samevalue heads[i].body bodies[i].body
  }
  for i in 0..tree.len { assert matches left.revisions[i] right.revisions[i] }
  assert index.len == bindings.len
  for i in 0..index.len {
    let x = index[i]
    let y = bindings[i]
    assert resolver.samefile x.file y.file && resolver.equal x.blob y.blob && resolver.samefile x.target y.target && x.active == y.active
  }
}

fn rejected r ref Replica, close Close = {
  use sys.fs.epochs
  var before = epochs.Selection { }
  assert attempt r before == epochs.Applied
  let selected = before
  var tree = rows
  var bodies = heads
  var proposal = copy r
  receive proposal Closed { close }
  assert attempt proposal before == epochs.Invalid
  var partial = close
  push partial.members epochs.Key { std.fs.Token { serial = 99 }, sha256 "absent independent member" }
  receive proposal Closed { partial }
  assert attempt proposal before == epochs.Invalid
  assert sys.fs.resolver.equal selected.head before.head && sameset selected.admitted before.admitted && sameset selected.open before.open
  agree tree bodies
}

const REPORT int = 2

fn descriptor text str -> std.fs.BlobInfo = std.fs.blobinfo text.len 0 0 (sha256 text)

fn report p ref Projection, text str -> Revision = {
  use sys.fs.resolver
  let id = resolver.index.lookup rows (file 1) "report"
  assert id == REPORT
  let row = resolver.rowof rows (file id)
  assert row >= 0 && resolver.equal rows[row].fields.body.bytes (descriptor text)
  assert heads.len == 1 && heads[0].id == id && resolver.samevalue heads[0].body rows[row].fields.body
  p.revisions[row]
}

fn refs text str -> buffer sys.fs.resolver.File = {
  var team = arr 1 sys.fs.resolver.File
  team[0] = file 1
  sys.fs.resolver.index.refs rows bindings team (descriptor text)
}

fn replay inputs slice Input -> Replica = {
  var replica = Replica { }
  for input in inputs { receive replica input }
  replica
}

-- Ben has remounted offline. Both he and Anne opened B1.
-- Restart at the visible B2 prefix from received records alone.
-- Anne never receives the excluded save.
fn authorhistory = {
  reset ()
  let draft = edit 0 10 "Ben"
  submit draft (birth draft REPORT 1 "report" (descriptor "draft"))
  checkout 1
  let notes = edit 1 11 "Ben"
  submit notes (writebody notes REPORT (descriptor "field notes"))
  let final = edit 1 20 "Anne"
  submit final (writebody final REPORT (descriptor "final"))
}

fn cases = {
  use sys.fs sys.fs.epochs
  fs.filesystem[0] = 1
  authorhistory ()
  let first = genesis ()
  let successor = sha256 "Anne closes Team epoch 1 on B1"
  var base = buffer 12 epochs.Key
  push base (key 0 "B1")
  let b1 = saved 0 first "B1" (buffer 12 epochs.Key)
  let b2 = saved 1 first "B2" base
  let a2 = saved 2 successor "A2" base
  let c = Closed { Close { successor, base } }
  var late = Replica { }
  var selected = epochs.Selection { }
  assert attempt late selected == epochs.Applied
  receive late c
  receive late a2
  assert attempt late selected == epochs.Waiting
  assert selected.admitted.len == 0 && rows.len == 1 && heads.len == 0
  receive late b2
  assert attempt late selected == epochs.Waiting
  receive late b1
  var early = Replica { }
  var inputs = buffer 8 Input
  push inputs b1
  push inputs b2
  for input in inputs { receive early input }
  var visible = project early
  let oldnotes = report visible "field notes"
  let earlyhits = refs "field notes"
  assert visible.admitted.len == 2 && earlyhits.len == 1 && fs.resolver.samefile earlyhits[0] (file REPORT)
  var restarted = replay inputs
  equivalent early restarted
  receive restarted a2
  equivalent early restarted
  var wrongmembers = base
  push wrongmembers (key 2 "A2")
  rejected restarted Close { successor, wrongmembers }
  receive restarted c
  equivalent late restarted
  var closed = project restarted
  let current = report closed "final"
  assert fs.resolver.equal current.membership successor && current.open.len == 1 && contains current.open (key 2 "A2")
  assert rows.len == 2 && closed.admitted.len == 2
  assert contains closed.admitted (key 0 "B1") && contains closed.admitted (key 2 "A2")
  assert fs.resolver.same heads[0].body.stamp log[2].edit.stamp
  let hits = refs "final"
  assert hits.len == 1 && fs.resolver.samefile hits[0] (file REPORT) && (refs "field notes").len == 0
  assert !matches oldnotes current
  push inputs a2
  push inputs c
  var finalview = late
  let firstpass = inputs
  for input in firstpass {
    receive late input
    receive restarted input
    equivalent finalview late
    equivalent finalview restarted
    push inputs input
  }
  var fresh = replay inputs
  equivalent finalview fresh
  var anne = Replica { }
  receive anne b1
  receive anne c
  receive anne a2
  equivalent finalview anne
  withdrawal b1 b2 c successor
  print "fs_resolver: epoch close, withdrawal and replay passed\n"
}

-- A separately visible B2-dependent birth exercises the inverse index.
-- A new-epoch alias passes the membership check. Its causal base
-- still includes B2, so the resolver must hold it outside the view.
fn withdrawal b1 Input, b2 Input, c Input, successor std.fs.Digest = {
  use sys.fs.resolver sys.fs
  checkout 3
  let e = edit 3 21 "Anne"
  var alias = birth e 3 1 "shortcut" ""
  alias.fields.body = resolver.Value { }
  alias.fields.alias = resolver.Alias { e.stamp, file REPORT }
  submit e alias
  var replica = Replica { }
  receive replica b1
  var before = project replica
  let olddraft = report before "draft"
  var draftrows = rows
  var draftheads = heads
  receive replica b2
  var notes = project replica
  let oldnotes = report notes "field notes"
  var both = buffer 12 fs.epochs.Key
  push both (key 0 "B1")
  push both (key 1 "B2")
  receive replica (saved 3 (genesis ()) "shortcut" both)
  var edited = project replica
  let withalias = report edited "field notes"
  assert std.fs.same oldnotes.selection withalias.selection && !matches oldnotes withalias
  var hits = refs "field notes"
  assert hits.len == 2 && resolver.index.contains hits (file REPORT) && resolver.index.contains hits (file 3)
  receive replica c
  var restored = project replica
  let fresh = report restored "draft"
  assert resolver.equal fresh.membership successor && fresh.open.len == 0
  let draftrefs = refs "draft"
  assert draftrefs.len == 1 && resolver.samefile draftrefs[0] (file REPORT)
  agree draftrows draftheads
  assert std.fs.same olddraft.selection fresh.selection
  assert !matches olddraft fresh && !matches oldnotes fresh
  assert restored.admitted.len == 1 && bindings.len == 1 && (refs "field notes").len == 0
  var clean = Replica { }
  receive clean c
  receive clean (saved 0 (genesis ()) "different statement" (buffer 12 fs.epochs.Key))
  var wrong = fs.epochs.Selection { }
  assert attempt clean wrong == fs.epochs.Waiting
  receive clean b1
  equivalent replica clean
  receive clean b2
  receive clean (saved 3 successor "epoch 2 shortcut" both)
  equivalent replica clean
}

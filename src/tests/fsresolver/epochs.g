-- Step 7, after verification: digest labels stand for authenticated statements
-- and membership heads. A slot addresses an immutable group in the author's log.
type Key = rec publication std.fs.Token, digest std.fs.Digest

-- Four authored groups, including the dependent in the withdrawal variation.
type Keys = buffer 4 Key

type Save = rec slot int, epoch std.fs.Digest, key Key
type Close = rec head std.fs.Digest, members Keys
type Input = enum Saved save Save | Closed close Close

fn genesis -> std.fs.Digest = sha256 "Team epoch 1"
fn key slot int, statement str -> Key = Key { sys.fs.publication.token log[slot].edit.stamp, sha256 statement }
fn saved slot int, epoch std.fs.Digest, statement str -> Input = Saved { Save { slot, epoch, key slot statement } }
fn samekey a Key, b Key -> bool = std.fs.same a.publication b.publication && sys.fs.resolver.equal a.digest b.digest

fn contains keys slice Key, key Key -> bool = {
  for k in keys { if samekey k key then return true }
  false
}

fn sameset a slice Key, b slice Key -> bool = {
  if a.len != b.len then return false
  for k in a { if !contains b k then return false }
  true
}

type Replica = rec saves buffer 4 Save, close opt Close

fn receive r ref Replica, input Input = {
  match input {
    Closed close => r.close = Some close
    Saved s => {
      for old in r.saves { if samekey old.key s.key then return }
      push r.saves s
    }
  }
}

-- The conditional revision's logical inputs. Keep them as values here so
-- the fixture can use the mounted resolver's row revision without prescribing
-- an encrypted mount's token encoding.
type Revision = rec membership std.fs.Digest, open Keys, selection std.fs.Token

fn matches a Revision, b Revision -> bool = sys.fs.resolver.equal a.membership b.membership && sameset a.open b.open && std.fs.same a.selection b.selection

type Projection = rec admitted Keys, revisions buffer 3 Revision

global bindings buffer sys.fs.resolver.index.Binding

-- An otherwise eligible save can still lack an admitted dependency.
fn project r ref Replica -> Projection = {
  use sys.fs.resolver sys.fs
  var groups = buffer resolver.Group
  var changes = buffer resolver.Fact
  var status = buffer resolver.Admission
  var candidates = buffer 4 Save
  let first = genesis ()
  let current = if let closed = r.close then closed.head else first
  for s in r.saves {
    if resolver.equal s.epoch first then {
      if let closed = r.close then { if !contains closed.members s.key then continue }
    } else if !resolver.equal s.epoch current then continue
    deliver s.slot groups changes
    push status resolver.Pending
    push candidates s
  }
  var result = Projection { }
  var work = resolver.Work { }
  resolver.admitted groups changes status (ref work)
  assert resolver.snapshot 1 groups changes status rows heads (ref work)
  var open = buffer 4 Key
  for i in 0..status.len {
    if status[i] != resolver.Ready then continue
    push result.admitted candidates[i].key
    if resolver.equal candidates[i].epoch current then push open candidates[i].key
  }
  for row in rows {
    let bodies = fs.projection.alternatives heads row.file.id
    push result.revisions Revision { current, open, fs.projection.revision row bodies }
  }
  bindings = resolver.index.rebuild rows
  result
}

fn equivalent a ref Replica, b ref Replica = {
  let left = project a
  var tree = rows
  var bodies = heads
  var index = bindings
  let right = project b
  agree tree bodies
  assert sameset left.admitted right.admitted
  for i in 0..tree.len { assert matches left.revisions[i] right.revisions[i] }
  assert index.len == bindings.len
  for i in 0..index.len {
    let x = index[i]
    let y = bindings[i]
    assert sys.fs.resolver.samefile x.file y.file && sys.fs.resolver.equal x.blob y.blob && sys.fs.resolver.samefile x.target y.target && x.active == y.active
  }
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
fn cases = {
  use sys.fs.resolver
  reset ()
  sys.fs.filesystem[0] = 1
  let draft = edit 0 10 "Ben"
  submit draft (birth draft REPORT 1 "report" (descriptor "draft"))
  checkout 1
  let notes = edit 1 11 "Ben"
  submit notes (writebody notes REPORT (descriptor "field notes"))
  let final = edit 1 20 "Anne"
  submit final (writebody final REPORT (descriptor "final"))
  let first = genesis ()
  let successor = sha256 "Anne closes Team epoch 1 on B1"
  let b1 = saved 0 first "B1"
  let b2 = saved 1 first "B2"
  let a2 = saved 2 successor "A2"
  var members = buffer 4 Key
  push members (key 0 "B1")
  let c = Closed { Close { successor, members } }
  var late = Replica { }
  let genesisview = project late
  receive late c
  receive late a2
  var waiting = project late
  assert waiting.admitted.len == 0 && rows.len == 1 && heads.len == 0 && bindings.len == 0
  assert !matches genesisview.revisions[0] waiting.revisions[0]
  var beforeb2 = late
  receive late b2
  equivalent beforeb2 late
  receive late b1
  var early = Replica { }
  var inputs = buffer 8 Input
  push inputs b1
  push inputs b2
  for input in inputs { receive early input }
  var visible = project early
  let oldnotes = report visible "field notes"
  let earlyhits = refs "field notes"
  assert visible.admitted.len == 2 && earlyhits.len == 1 && resolver.samefile earlyhits[0] (file REPORT)
  var restarted = replay inputs
  equivalent early restarted
  receive restarted a2
  equivalent early restarted
  receive restarted c
  equivalent late restarted
  var closed = project restarted
  let current = report closed "final"
  assert resolver.equal current.membership successor && current.open.len == 1 && contains current.open (key 2 "A2")
  assert rows.len == 2 && closed.admitted.len == 2
  assert contains closed.admitted (key 0 "B1") && contains closed.admitted (key 2 "A2")
  assert resolver.same heads[0].body.stamp final.stamp
  let hits = refs "final"
  assert hits.len == 1 && resolver.samefile hits[0] (file REPORT) && (refs "field notes").len == 0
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
  print "fsresolver: epoch close, withdrawal and replay passed\n"
}

-- A separately visible B2-dependent birth exercises the inverse index.
-- A new-epoch alias passes the membership check. Its causal base
-- still includes B2, so the resolver must hold it outside the view.
fn withdrawal b1 Input, b2 Input, c Input, successor std.fs.Digest = {
  use sys.fs.resolver std.fs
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
  receive replica (saved 3 (genesis ()) "shortcut")
  var edited = project replica
  let withalias = report edited "field notes"
  assert fs.same oldnotes.selection withalias.selection && !matches oldnotes withalias
  var hits = refs "field notes"
  assert hits.len == 2 && resolver.index.contains hits (file REPORT) && resolver.index.contains hits (file 3)
  receive replica c
  var restored = project replica
  let fresh = report restored "draft"
  assert resolver.equal fresh.membership successor && fresh.open.len == 0
  let draftrefs = refs "draft"
  assert draftrefs.len == 1 && resolver.samefile draftrefs[0] (file REPORT)
  agree draftrows draftheads
  assert fs.same olddraft.selection fresh.selection
  assert !matches olddraft fresh && !matches oldnotes fresh
  assert restored.admitted.len == 1 && bindings.len == 1 && (refs "field notes").len == 0
  var clean = Replica { }
  receive clean c
  receive clean (saved 0 (genesis ()) "different statement")
  var wrong = project clean
  assert wrong.admitted.len == 0 && rows.len == 1
  receive clean b1
  equivalent replica clean
  receive clean b2
  receive clean (saved 3 successor "epoch 2 shortcut")
  equivalent replica clean
}

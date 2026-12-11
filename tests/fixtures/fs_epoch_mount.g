-- Init gives this test owner the record space. Its clients have the same
-- Attach contract as sys.fs. The boot's first ID selects the delivery phase.
fn successor -> std.fs.Digest = sha256 "Anne closes Team epoch 1 on B1"

fn event n int -> buffer byte = {
  use fs_resolver.epochs sys.fs
  let first = epochs.genesis ()
  if n == 0 then return fs.epoch_wire.founding first
  var base = buffer fs.epochs.Key
  let b1 = epochs.key 0 "B1"
  if n != 1 then push base b1
  if n == 4 then return fs.epoch_wire.close first fs.epochs.Close { successor (), base }
  let slot = n - 1
  let g = fs_resolver.log[slot]
  let edit = fs.resolver.expanded fs_resolver.log g
  let key = epochs.key slot (if n == 1 then "B1" else if n == 2 then "B2" else "A2")
  let save = fs.epochs.Save { (if n == 3 then successor () else first), key, base, edit, g.start, g.count }
  fs.epoch_wire.statement save fs_resolver.facts[g.start..g.start + g.count]
}

fn deliver bytes str -> std.fs.Status = {
  var remote = sys.fs.Saved { }
  sys.fs.epoch_archive.receive bytes remote true
}

fn receive n int = { assert deliver (event n) == std.fs.Ok }

fn seed = {
  for i in 0..3 {
    use sys.fs.blobs
    let text = if i == 0 then "draft" else if i == 1 then "field notes" else "final"
    assert blobs.begin text.len == blobs.Ok && blobs.append text == blobs.Ok && (blobs.seal 0 0).status == blobs.Ok
  }
  receive 0
}

global client std.fs.Session

fn request q std.fs.Request -> std.fs.Reply = std.fs.call (ref client) q
fn result q std.fs.Request -> std.fs.Result = std.fs.result (request q)
fn open mode int, expected std.fs.Token -> std.fs.Result = std.fs.result (request std.fs.Request { op = std.fs.OPEN, path = "report", mode = mode, expected = expected })
fn close file std.fs.Token, number u64 -> std.fs.Result = std.fs.result (request std.fs.Request { op = std.fs.CLOSE, file = file, mode = std.fs.SYNC, request = fs_client.id number })

fn fenced = {
  use std.fs
  assert sys.fs.epoch_archive.fence == fs.Unavailable && sys.fs.history.len == 1 && sys.fs.epoch_archive.records.len == 4
  assert (open fs.READ (fs.any ())).status == fs.Unavailable
  assert (open fs.WRITE (fs.any ())).status == fs.Conflict
  assert (result fs.Request { op = fs.LOOKUP, offset = 2 }).status == fs.Unavailable
  assert (result fs.Request { op = fs.LIST }).status == fs.Unavailable
  assert (result fs.Request { op = fs.REFS, count = 32 }).status == fs.Unavailable
}

-- Each refusal must leave the waiting journal able to accept the real B1.
fn invalidsuccessor = {
  use sys.fs.epochs sys.fs
  let key = fs_resolver.epochs.key 1 "B2"
  var members = buffer epochs.Key
  push members key
  let head = sha256 "bad successor"
  assert deliver (fs.epoch_wire.close (successor ()) epochs.Close { head, members }) == std.fs.Damaged
  push members epochs.Key { key.publication, sha256 "other statement" }
  assert deliver (fs.epoch_wire.close (successor ()) epochs.Close { head, members }) == std.fs.Damaged
  trim members
  push members (fs_resolver.epochs.key 0 "different B1")
  assert deliver (fs.epoch_wire.close (successor ()) epochs.Close { head, members }) == std.fs.Damaged
  var misplaced = event 1
  store misplaced 32 head
  assert deliver misplaced == std.fs.Damaged
  fenced ()
  print "epoch: refused malformed successor while waiting for B1\n"
}

-- Structurally valid births for a membership head still in transit.
fn birthkey n int -> sys.fs.epochs.Key = sys.fs.epochs.Key { sys.fs.publication.token (fs_resolver.edit 0 (u64 (n + 100)) "").stamp, sha256 (encode n) }

fn births n int, width int, head std.fs.Digest -> buffer byte = {
  use sys.fs
  let edit = fs_resolver.edit 0 (u64 (n + 100)) ""
  var facts = buffer fs.resolver.Fact
  for i in 0..width {
    push facts fs.resolver.Fact { op = fs.resolver.Birth, id = i + 10, parent = (if i == 0 then 1 else i + 9), name = "entry", rank = 1, origin = edit.stamp }
  }
  let s = fs.epochs.Save { epoch = head, key = birthkey n, edit = edit, count = width }
  fs.epoch_wire.statement s facts
}

fn capacity byfacts bool = {
  use sys.fs
  let width = if byfacts then fs.epoch_wire.MEMBER_FACTS else 1
  let other = sha256 "unknown head"
  if byfacts then assert deliver (births 100 (width + 1) other) == std.fs.Full
  let n = if byfacts then fs.epoch_wire.FACTS / width - 1 else fs.epoch_wire.STATEMENTS - 1
  for i in 0..n { assert deliver (births i width other) == std.fs.Ok }
  if byfacts then {
    var members = buffer fs.epochs.Key
    push members (birthkey 99)
    assert deliver (fs.epoch_wire.close (fs_resolver.epochs.genesis ()) fs.epochs.Close { successor (), members }) == std.fs.Ok
    members[0] = birthkey 100
    let later = fs.epoch_wire.close (successor ()) fs.epochs.Close { sha256 "later close", members }
    assert deliver later == std.fs.Full
  } else receive 4
  assert fs.epoch_archive.fence == std.fs.Unavailable && fs.epoch_archive.records.len == n + 2
  assert deliver (births n 1 other) == std.fs.Full
  assert fs.epoch_archive.records.len == n + 2
  print "epoch: missing member capacity reserved\n"
}

-- B1 and B2 are known. The missing member cannot supply the omitted B1
-- dependency, so receiving this close must leave "field notes" current.
fn omittedbase = {
  use sys.fs
  var members = buffer fs.epochs.Key
  push members (fs_resolver.epochs.key 1 "B2")
  push members (birthkey 100)
  let close = fs.epoch_wire.close (fs_resolver.epochs.genesis ()) fs.epochs.Close { successor (), members }
  assert deliver close == std.fs.Damaged
  assert fs.epoch_archive.fence == std.fs.Ok && fs.epoch_archive.records.len == 3
}

-- The dependent supplies two equal clocks. Neither dependency can advance
-- the other's placement rank or belong to an epoch that observes it.
fn impossibleclock = {
  use sys.fs.resolver sys.fs fs_resolver.epochs
  var edit = resolver.expanded fs_resolver.log fs_resolver.log[2]
  var ctx = buffer resolver.Stamp
  push ctx edit.context[0]
  let x = birthkey 99
  push ctx resolver.Stamp { 1, x.publication.epoch, x.publication.serial }
  edit.context = ctx
  var moves = resolver.edit.move fs_resolver.rows (fs_resolver.file 2) (fs_resolver.file 1) "moved" edit.stamp
  var base = buffer resolver.Row
  assert moves.len == 1 && resolver.validgroup base moves edit true
  moves[0].rank = 3
  assert !resolver.validgroup base moves edit true
  moves[0].rank = 2
  push moves resolver.Fact { op = resolver.Fallback, id = 3, parent = 1, name = "restored", rank = 2, origin = ctx[0] }
  assert !resolver.validgroup base moves edit true
  var deps = buffer fs.epochs.Key
  push deps (epochs.key 0 "B1")
  push deps x
  let key = epochs.key 2 "A2 claiming X at clock 1"
  let g = fs_resolver.log[2]
  let s = fs.epochs.Save { successor (), key, deps, edit, g.start, g.count }
  assert deliver (fs.epoch_wire.statement s fs_resolver.facts[g.start..g.start + g.count]) == std.fs.Ok
  var members = buffer fs.epochs.Key
  push members key
  push members x
  let bad = fs.epoch_wire.close (successor ()) fs.epochs.Close { sha256 "impossible clocks", members }
  assert deliver bad == std.fs.Damaged
}

-- The valid child-first chain reaches B1's file. Each malformed variant
-- contradicts a rule that can be checked with B1 still absent.
fn directories variant int -> sys.fs.epochs.Key = {
  use sys.fs.resolver sys.fs
  let edit = fs_resolver.edit 1 99 ""
  var deps = buffer fs.epochs.Key
  push deps (fs_resolver.epochs.key 0 "B1")
  var changes = buffer resolver.Fact
  push changes resolver.Fact { op = resolver.Birth, id = 3, parent = 4, name = "inner", rank = 1, origin = edit.stamp }
  push changes resolver.Fact { op = resolver.Birth, id = 4, parent = (if variant == 1 then 3 else 2), name = "outer", rank = 1, origin = edit.stamp }
  if variant == 2 then changes[0].fields.kind = resolver.Value { edit.context[0], "inherited" }
  if variant == 3 then {
    var fields = fs_resolver.facts[0].fields
    fields.alias = resolver.Alias { edit.stamp, fs_resolver.file 9 }
    changes[0] = resolver.Fact { op = resolver.Change, id = 2, fields = fields }
  }
  if variant == 4 then changes[0] = resolver.Fact { op = resolver.Fallback, id = 2, parent = 1, name = "report", rank = 2, origin = edit.context[0] }
  if variant >= 5 then changes[0] = resolver.Fact { op = resolver.Move, id = 2, fields = fs_resolver.facts[0].fields, parent = 1, name = "moved", rank = (if variant == 5 then 1 else 3), origin = edit.stamp }
  let key = fs.epochs.Key { fs.publication.token edit.stamp, sha256 (encode variant) }
  let s = fs.epochs.Save { successor (), key, deps, edit, 0, changes.len }
  assert deliver (fs.epoch_wire.statement s changes) == std.fs.Ok
  key
}

fn refusedclose variant int = {
  use sys.fs
  receive 4
  var members = buffer fs.epochs.Key
  push members (directories variant)
  let close = fs.epoch_wire.close (successor ()) fs.epochs.Close { sha256 "malformed successor", members }
  assert deliver close == std.fs.Damaged
  assert fs.epoch_archive.fence == std.fs.Unavailable && fs.epoch_archive.records.len == 3 && fs.history.len == 1
  print "epoch: refused successor " variant " at journal 3\n"
}

fn queuedclose = {
  use sys.fs sys.fs.tree
  receive 4
  impossibleclock ()
  receive 3
  var members = buffer fs.epochs.Key
  push members (fs_resolver.epochs.key 2 "A2")
  push members (directories 0)
  let head = sha256 "Anne closes epoch 2 on A2"
  assert deliver (fs.epoch_wire.close (successor ()) fs.epochs.Close { head, members }) == std.fs.Ok
  assert fs.epoch_archive.fence == std.fs.Unavailable && fs.history.len == 1
  receive 1
  assert fs.epoch_archive.fence == std.fs.Ok && fs.blobs.same fs.epoch_archive.selected.head head && fs.history.len == 2
  assert tree.byid 4 >= 0 && tree.byid 3 >= 0
  assert tree.child (tree.byid 2) "outer" == tree.byid 4 && tree.child (tree.byid 4) "inner" == tree.byid 3
  print "epoch: queued closes completed together\n"
}

fn witnessedclose known bool = {
  use sys.fs sys.fs.epochs
  let first = fs_resolver.epochs.genesis ()
  let x = birthkey 0
  var members = buffer epochs.Key
  push members (fs_resolver.epochs.key 0 "B1")
  push members x
  assert deliver (fs.epoch_wire.close first epochs.Close { successor (), members }) == std.fs.Ok
  if known then receive 1 else assert deliver (births 0 1 first) == std.fs.Ok
  var edit = fs_resolver.edit 1 99 ""
  var ctx = buffer fs.resolver.Stamp
  push ctx edit.context[0]
  push ctx fs.resolver.Stamp { 1, x.publication.epoch, x.publication.serial }
  edit.context = ctx
  var moves = fs.resolver.edit.move fs_resolver.rows (fs_resolver.file 2) (fs_resolver.file 1) "moved" edit.stamp
  moves[0].fields.body.bytes = fs_resolver.epochs.descriptor "field notes"
  let k = epochs.Key { fs.publication.token edit.stamp, sha256 "wrong B1 witness" }
  let s = epochs.Save { successor (), k, members, edit, 0, moves.len }
  assert deliver (fs.epoch_wire.statement s moves) == std.fs.Ok
  var next = buffer epochs.Key
  push next k
  let status = deliver (fs.epoch_wire.close (successor ()) epochs.Close { sha256 "later", next })
  assert status == (if known then std.fs.Damaged else std.fs.Ok)
  assert fs.history.len == 1 && fs.epoch_archive.records.len == (if known then 4 else 5)
  print "epoch: witness close at journal " fs.epoch_archive.records.len "\n"
}

fn finishwitness known bool = {
  use std.fs sys.fs.epoch_archive fs_resolver.epochs sys.fs.blobs sys.fs.publication
  let done, retired = channel int 1
  let tx, requests = channel fs.Request 1
  let answers, rx = channel fs.Reply 1
  let port = fs.Attach { rx = requests, tx = answers, scope = 1, acknowledge = true }
  let worker = spawn coro sys.fs.serve 1 9002 port fs.Ok sys.fs.shared.Client { } sys.fs.membership.journal.Gate { } false (clone done)
  let attach = try recv rx
  assert attach.status == fs.Ok
  var root = fs.Session { Some tx, Some rx, false }
  if epoch_archive.fence != fs.Ok then assert (fs.open (ref root) "child" fs.WRITE (fs.any ())).status == fs.Conflict
  let before = fs.lookup (ref root) 1
  assert before.status == epoch_archive.fence
  if before.status == fs.Ok then assert (fs.close (ref root) before.file 0 fs.RequestId { }).status == fs.Ok
  let missing = if known then births 0 1 (epochs.genesis ()) else event 1
  assert deliver missing == fs.Ok
  assert deliver missing == fs.Ok
  assert blobs.same epoch_archive.selected.head (successor ()) && epoch_archive.selected.admitted.len == 2 && epoch_archive.selected.open.len == 0
  assert epoch_archive.fence == (if known then fs.Ok else fs.Damaged)
  assert sys.fs.history.len == 2 && epoch_archive.records.len == (if known then 5 else 6) && sys.fs.projection.check ()
  let row = publication.rows[sys.fs.resolver.rowof publication.rows (publication.file 2)]
  assert blobs.same row.name "report" && blobs.same row.fields.body.bytes (epochs.descriptor "draft")
  assert (fs.lookup (ref root) 2).status == (if known then fs.Ok else fs.Damaged)
  if !known then assert (fs.open (ref root) "child" fs.WRITE (fs.any ())).status == fs.Conflict
  root = fs.Session { }
  assert try recv retired == 1 && try await worker == 0
  let tx2, requests2 = channel fs.Request 1
  let answers2, rx2 = channel fs.Reply 1
  let port2 = fs.Attach { rx = requests2, tx = answers2, scope = 2, acknowledge = true }
  let reworker = spawn coro sys.fs.serve 1 9003 port2 fs.Ok sys.fs.shared.Client { } sys.fs.membership.journal.Gate { } false done
  let reattach = try recv rx2
  assert reattach.status == epoch_archive.fence
  var report = fs.Session { Some tx2, Some rx2, false }
  if known then {
    assert (fs.lookup (ref report) 2).status == fs.Ok
    assert (fs.lookup (ref report) 1).status == fs.Missing
  }
  report = fs.Session { }
  assert try recv retired == 1 && try await reworker == 0
  print "epoch: preserved predecessor at generation 2 journal " epoch_archive.records.len "\n"
}

fn pendingtail finish bool = {
  use sys.fs
  if !finish then {
    receive 4
    var alternate = event 3
    store alternate 64 (sha256 "another A2")
    assert deliver alternate == std.fs.Ok
    var keys = buffer fs.epochs.Key
    push keys (fs_resolver.epochs.key 2 "A2")
    assert deliver (fs.epoch_wire.close (successor ()) fs.epochs.Close { sha256 "next", keys }) == std.fs.Ok
    receive 1
  }
  assert fs.epoch_archive.fence == std.fs.Unavailable && fs.epoch_archive.selected.open.len == 0 && fs.history.len == 2
  assert fs.blobs.same fs.epoch_archive.selected.head (successor ()) && fs.epoch_archive.selected.admitted.len == 1
  print "epoch: completed predecessor behind waiting successor\n"
  if finish then {
    receive 3
    assert fs.epoch_archive.fence == std.fs.Ok && fs.history.len == 3 && fs.projection.check ()
    print "epoch: completed successor at generation 3\n"
  }
}

-- Both statements give birth to File ID 10. The same policy can be
-- refused on arrival or disproved after commit, depending on delivery order.
fn conflictingbirths phase int = {
  use sys.fs sys.fs.epoch_archive
  let first = fs_resolver.epochs.genesis ()
  var keys = buffer fs.epochs.Key
  push keys (birthkey 0)
  push keys (birthkey 1)
  let close = fs.epoch_wire.close first fs.epochs.Close { successor (), keys }
  if phase != 81 then {
    receive 1
    assert deliver (births 0 1 first) == std.fs.Ok
    if phase == 82 then {
      assert deliver (births 1 1 first) == std.fs.Ok
      assert deliver close == std.fs.Damaged
      assert epoch_archive.fence == std.fs.Ok && epoch_archive.records.len == 4
      print "epoch: conflicting close refused before commit\n"
      return
    }
    assert deliver close == std.fs.Ok
    assert epoch_archive.fence == std.fs.Unavailable && epoch_archive.records.len == 4
    print "epoch: committed close waits for second birth\n"
  } else {
    for _ in 0..2 { assert deliver (births 1 1 first) == std.fs.Ok }
    assert epoch_archive.fence == std.fs.Damaged && epoch_archive.records.len == 5
    assert (open std.fs.READ (std.fs.any ())).status == std.fs.Damaged
    print "epoch: conflicting member retained at journal 5\n"
  }
  assert fs.history.len == 3 && fs.blobs.same epoch_archive.selected.head first
  assert epoch_archive.selected.open.len == 2 && fs.tree.child 0 "entry" == fs.tree.byid 10 && fs.projection.check ()
}

fn checkfinal generation int = {
  use sys.fs fs_resolver.epochs
  let s = fs.epoch_archive.selected
  assert fs.epoch_archive.fence == std.fs.Ok && fs.blobs.same s.head (successor ()) && s.admitted.len == 2 && s.open.len == 1
  assert fs.epochs.contains s.admitted (epochs.key 0 "B1") && fs.epochs.contains s.open (epochs.key 2 "A2")
  assert fs.history.len == generation && fs.epoch_archive.records.len == 5
  assert fs.publication.rows.len == 2 && fs.projection.currentheads.len == 1 && fs.projection.check ()
  let node = fs.tree.child 0 "report"
  assert fs.tree.nodes[node].id == 2 && fs.blobs.same (fs.tree.infoat node generation).descriptor (epochs.descriptor "final")
  for i in 0..5 { receive i }
  assert fs.history.len == generation && fs.epoch_archive.records.len == 5
  print "epoch: recovered generation " generation " journal 5; duplicate replay unchanged\n"
}

-- Supply the exact locally verified body statement. A normal client
-- still has to pass conditional open and close and publish the matching edit.
fn approve = {
  use sys.fs
  let row = fs.publication.rows[1]
  let k = fs_resolver.epochs.key 0 "B1"
  var deps = buffer fs.epochs.Key
  push deps k
  let token = std.fs.Token { fs.epoch, u64 (fs.history.len + 1) }
  let ctx = fs.publication.context ()
  let edit = fs.publication.event token ctx
  var fields = row.fields
  fields.body = fs.resolver.Value { edit.stamp, fs_epoch_read.checkedbody () }
  let fact = fs.resolver.Fact { op = fs.resolver.Change, id = 2, fields = fields }
  var changes = buffer fs.resolver.Fact
  push changes fact
  let save = fs.epochs.Save { successor (), fs.epochs.Key { token, sha256 "Anne checks report" }, deps, edit, 0, 1 }
  assert fs.epoch_archive.prepare (fs.epoch_wire.statement save changes) == std.fs.Ok
  fs.epoch_archive.approvedroot = 1
}

-- This open-epoch birth depends on B2. Withdrawing it must remove the
-- inverse alias row as well as the direct field-notes row.
fn shortcut = {
  use sys.fs fs_resolver.epochs
  let edit = fs_resolver.edit 3 21 "Anne"
  var base = buffer fs.epochs.Key
  push base (epochs.key 0 "B1")
  push base (epochs.key 1 "B2")
  var facts = buffer fs.resolver.Fact
  let fields = fs.resolver.Fields { alias = fs.resolver.Alias { edit.stamp, fs.publication.file 2 } }
  push facts fs.resolver.Fact { op = fs.resolver.Birth, id = 3, parent = 1, name = "shortcut", rank = 1, origin = edit.stamp, fields = fields }
  let key = fs.epochs.Key { fs.publication.token edit.stamp, sha256 "Ben's report shortcut" }
  let save = fs.epochs.Save { epochs.genesis (), key, base, edit, 0, 1 }
  assert deliver (fs.epoch_wire.statement save facts) == std.fs.Ok
}

fn withdrawal = {
  use std.fs sys.fs.blobs
  seed ()
  receive 1
  let draft = open fs.READ (fs.any ())
  let writer1 = open fs.WRITE draft.info.revision
  receive 2
  let notes = open fs.READ (fs.any ())
  let writer2 = open fs.WRITE notes.info.revision
  assert writer1.status == fs.Ok && writer2.status == fs.Ok && !fs.same draft.info.revision notes.info.revision
  shortcut ()
  fs_refs.members (ref client) notes.info.blob 2 3 0 0
  receive 4
  assert sys.fs.backlinks.check ()
  fs_refs.members (ref client) notes.info.blob 0 0 0 0
  fs_refs.members (ref client) draft.info.blob 2 0 0 0
  let restored = open fs.READ (fs.any ())
  assert restored.status == fs.Ok && restored.info.file == 2 && blobs.same restored.info.descriptor draft.info.descriptor
  assert (open fs.WRITE draft.info.revision).status == fs.Conflict && (open fs.WRITE notes.info.revision).status == fs.Conflict
  assert (close writer1.file 91).status == fs.Conflict && (close writer2.file 92).status == fs.Conflict
  let pinned = request fs.Request { op = fs.GET, file = notes.file, count = 32 }
  assert pinned.status == fs.Ok && blobs.same pinned.data[0..pinned.count] "field notes"
  let head = request fs.Request { op = fs.HEAD, file = notes.file }
  assert head.status == fs.Ok && blobs.same head.info.blob notes.info.blob
  let now = request fs.Request { op = fs.GET, file = restored.file, count = 32 }
  assert now.status == fs.Ok && blobs.same now.data[0..now.count] "draft"
  let prepare = result fs.Request { op = fs.COPY_PREPARE, destination = restored.file, filesystem = restored.info.filesystem, path = "copy", request = fs_client.id 95 }
  assert prepare.status == fs.Denied
  let unapproved = open fs.WRITE restored.info.revision
  assert unapproved.status == fs.Ok && (close unapproved.file 96).status == fs.Denied
  approve ()
  let denied = open fs.WRITE restored.info.revision
  let wrong = sha256 (fs.blobinfo 0 0 (load int (fs_epoch_read.checkedbody ()) 24) (sha256 ""))
  assert (blobs.pin wrong).status == blobs.Unavailable
  assert denied.status == fs.Ok && (close denied.file 94).status == fs.Denied
  assert (blobs.pin wrong).status == blobs.Unavailable
  let spilled = open fs.WRITE restored.info.revision
  let offset = sys.fs.STAGE_BYTES
  let sparse, length = fs.write (ref client) spilled.file offset "x"
  assert sparse == fs.Ok && length == 1
  let slot = sys.fs.slot 9001 spilled.file
  let hashed, sum = blobs.digest slot "" (offset + 1) { sys.fs.files[slot].hashstate != sys.fs.Retired }
  let spillid = sha256 (fs.blobinfo (offset + 1) 0 (load int (fs_epoch_read.checkedbody ()) 24) sum)
  assert hashed == blobs.Ok && (close spilled.file 98).status == fs.Denied
  assert (blobs.pin spillid).status == blobs.Unavailable
  let metadata = open fs.WRITE restored.info.revision
  let put, _ = fs.write (ref client) metadata.file 0 "checked"
  assert put == fs.Ok && (fs.setinfo (ref client) metadata.file (fs_aliases.kind "other")).status == fs.Ok
  assert (close metadata.file 97).status == fs.Denied
  assert (blobs.pin (sha256 (fs_epoch_read.checkedbody ()))).status == blobs.Unavailable
  let fresh = open fs.WRITE restored.info.revision
  let wrote, n = fs.write (ref client) fresh.file 0 "checked"
  assert fresh.status == fs.Ok && wrote == fs.Ok && n == 7
  let saved = close fresh.file 93
  assert saved.status == fs.Ok && saved.info.file == 2 && !fs.same saved.info.revision restored.info.revision
  print "epoch: draft restored, pinned notes read, both stale opens and closes conflicted, fresh close published\n"
}

-- A future version occupies a real journal slot, written with a valid
-- store checksum. Reopening must refuse the archive, including its prefix.
fn main = {
  use sys.fs sys.fs.epoch_archive fs_resolver.epochs
  let _, boot = endpoint fs.Mount
  var m = try recv boot
  assert fs.mount m == std.fs.Ok
  epochs.authorhistory ()
  let tx, requests = channel std.fs.Request 1
  let answers, rx = channel std.fs.Reply 1
  let done, retired = channel int 1
  let port = std.fs.Attach { rx = requests, tx = answers, scope = 1 }
  let worker = spawn coro fs.serve 0 9001 port std.fs.Ok fs.shared.Client { } fs.membership.journal.Gate { } false done
  client = std.fs.Session { Some tx, Some rx, false }
  let phase = m.first
  if phase == 9 then {
    seed ()
  } else if phase == 10 then {
    seed ()
    let edit = open std.fs.WRITE (std.fs.any ())
    assert edit.status == std.fs.Ok
    receive 4
    receive 3
    receive 2
    fenced ()
    invalidsuccessor ()
    assert (close edit.file 90).status == std.fs.Conflict
    receive 1
    checkfinal 2
  } else if phase == 11 then {
    fenced ()
    print "epoch: recovered fenced generation 1 journal 4\n"
  } else if phase == 12 then {
    fenced ()
    receive 1
    checkfinal 2
  } else if phase == 13 then {
    checkfinal 2
  } else if phase == 20 then {
    seed ()
    receive 1
    receive 2
    omittedbase ()
    assert fs.history.len == 3 && fs.projection.check ()
  } else if phase == 21 then {
    assert fs.history.len == 3 && epoch_archive.records.len == 3
    receive 3
    assert fs.history.len == 3
    receive 4
    checkfinal 4
  } else if phase == 22 then {
    checkfinal 4
  } else if phase == 40 then {
    var bytes = event 1
    bytes[7] = 50
    assert epoch_archive.storeevent bytes epoch_archive.Receipt { } 2 true 0 == std.fs.Ok
    print "epoch: installed unknown record version\n"
  } else if phase == 30 then {
    withdrawal ()
  } else if phase == 50 || phase == 51 then {
    capacity (phase == 51)
  } else if phase == 53 then {
    queuedclose ()
  } else if phase == 70 || phase == 71 then {
    witnessedclose (phase == 70)
  } else if phase == 72 || phase == 73 then {
    finishwitness (phase == 72)
  } else if phase == 75 || phase == 76 then {
    pendingtail (phase == 76)
  } else if phase >= 80 && phase <= 82 then {
    conflictingbirths phase
  } else if phase >= 61 && phase <= 66 then {
    refusedclose (phase - 60)
  } else if phase == 56 then {
    assert epoch_archive.fence == std.fs.Unavailable && epoch_archive.records.len == 3 && fs.history.len == 1
    receive 1
    assert epoch_archive.fence == std.fs.Ok && fs.blobs.same epoch_archive.selected.head (successor ()) && epoch_archive.records.len == 4 && fs.history.len == 2
    assert fs.tree.byid 3 < 0 && fs.tree.byid 4 < 0 && fs.projection.check ()
    print "epoch: predecessor completed at generation 2 journal 4\n"
  } else if phase == 52 then {
    assert epoch_archive.fence == std.fs.Unavailable
    if epoch_archive.saves.len == fs.epoch_wire.STATEMENTS - 1 then receive 1 else {
      let x = births 99 fs.epoch_wire.MEMBER_FACTS (epochs.genesis ())
      assert deliver x == std.fs.Ok
      assert fs.publication.facts.len == fs.epoch_wire.FACTS
    }
    assert epoch_archive.fence == std.fs.Ok && fs.history.len == 2 && fs.projection.check ()
    print "epoch: member consumed its reservation after reboot\n"
  } else panic "unknown epoch fixture"
  client = std.fs.Session { }
  assert try recv retired == 0 && try await worker == 0
  -- This journal fixture serves the file client only.
  m.source = None
  fs.sessions m std.fs.Ok
}

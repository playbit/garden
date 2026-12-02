-- Init gives this test owner the record space. Its clients have the same
-- Attach contract as sys.fs. The boot's first ID selects the delivery phase.
fn successor -> std.fs.Digest = sha256 "Anne closes Team epoch 1 on B1"

fn event n int -> buffer byte = {
  use fsresolver.epochs sys.fs
  let first = epochs.genesis ()
  if n == 0 then return fs.epochwire.founding first
  var base = buffer fs.epochs.Key
  let b1 = epochs.key 0 "B1"
  if n != 1 then push base b1
  if n == 4 then return fs.epochwire.close first fs.epochs.Close { successor (), base }
  let slot = n - 1
  let g = fsresolver.log[slot]
  let edit = fs.resolver.expanded fsresolver.log g
  let key = epochs.key slot (if n == 1 then "B1" else if n == 2 then "B2" else "A2")
  let save = fs.epochs.Save { (if n == 3 then successor () else first), key, base, edit, g.start, g.count }
  fs.epochwire.statement save fsresolver.facts[g.start..g.start + g.count]
}

fn receive n int = {
  var saved = sys.fs.Saved { }
  assert sys.fs.epocharchive.receive (event n) saved true == std.fs.Ok
}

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
fn close file std.fs.Token, number u64 -> std.fs.Result = std.fs.result (request std.fs.Request { op = std.fs.CLOSE, file = file, mode = std.fs.SYNC, request = fsclient.id number })

fn fenced = {
  use std.fs
  assert sys.fs.epocharchive.waiting && sys.fs.history.len == 1 && sys.fs.epocharchive.records.len == 4
  assert (open fs.READ (fs.any ())).status == fs.Unavailable
  assert (open fs.WRITE (fs.any ())).status == fs.Conflict
  assert (result fs.Request { op = fs.LOOKUP, offset = 2 }).status == fs.Unavailable
  assert (result fs.Request { op = fs.LIST }).status == fs.Unavailable
  assert (result fs.Request { op = fs.REFS, count = 32 }).status == fs.Unavailable
}

-- The predecessor is still waiting for B1. This close has two distinct
-- statement digests for the same publication, even after key sorting.
fn invalidsuccessor = {
  use sys.fs
  let key = fsresolver.epochs.key 1 "B2"
  var members = buffer fs.epochs.Key
  push members key
  push members fs.epochs.Key { key.publication, sha256 "other statement" }
  let bytes = fs.epochwire.close (successor ()) fs.epochs.Close { sha256 "bad successor", members }
  var remote = fs.Saved { }
  assert fs.epocharchive.receive bytes remote true == std.fs.Damaged
  fenced ()
  print "epoch: refused malformed successor while waiting for B1\n"
}

fn checkfinal generation int = {
  use sys.fs fsresolver.epochs
  let s = fs.epocharchive.selected
  assert !fs.epocharchive.waiting && fs.blobs.same s.head (successor ()) && s.admitted.len == 2 && s.open.len == 1
  assert fs.epochs.contains s.admitted (epochs.key 0 "B1") && fs.epochs.contains s.open (epochs.key 2 "A2")
  assert fs.history.len == generation && fs.epocharchive.records.len == 5
  assert fs.publication.rows.len == 2 && fs.projection.currentheads.len == 1 && fs.projection.check ()
  let node = fs.tree.child 0 "report"
  assert fs.tree.nodes[node].id == 2 && fs.blobs.same (fs.tree.infoat node generation).descriptor (epochs.descriptor "final")
  for i in 0..5 { receive i }
  assert fs.history.len == generation && fs.epocharchive.records.len == 5
  print "epoch: recovered generation " generation " journal 5; duplicate replay unchanged\n"
}

fn checkedbody -> std.fs.BlobInfo = std.fs.blobinfo 7 0 1701000000123 (sha256 "checked")

-- Supply the exact locally verified body statement. A normal client
-- still has to pass conditional open and close and publish the matching edit.
fn approve = {
  use sys.fs
  let row = fs.publication.rows[1]
  let k = fsresolver.epochs.key 0 "B1"
  var deps = buffer fs.epochs.Key
  push deps k
  let token = std.fs.Token { fs.epoch, u64 (fs.history.len + 1) }
  let ctx = fs.publication.context ()
  let edit = fs.publication.event token ctx
  var fields = row.fields
  fields.body = fs.resolver.Value { edit.stamp, checkedbody () }
  let fact = fs.resolver.Fact { op = fs.resolver.Change, id = 2, fields = fields }
  var changes = buffer fs.resolver.Fact
  push changes fact
  let save = fs.epochs.Save { successor (), fs.epochs.Key { token, sha256 "Anne checks report" }, deps, edit, 0, 1 }
  assert fs.epocharchive.prepare (fs.epochwire.statement save changes) == std.fs.Ok
  fs.epocharchive.approvedroot = 1
}

-- This open-epoch birth depends on B2. Withdrawing it must remove the
-- inverse alias row as well as the direct field-notes row.
fn shortcut = {
  use sys.fs fsresolver.epochs
  let edit = fsresolver.edit 3 21 "Anne"
  var base = buffer fs.epochs.Key
  push base (epochs.key 0 "B1")
  push base (epochs.key 1 "B2")
  var facts = buffer fs.resolver.Fact
  let fields = fs.resolver.Fields { alias = fs.resolver.Alias { edit.stamp, fs.publication.file 2 } }
  push facts fs.resolver.Fact { op = fs.resolver.Birth, id = 3, parent = 1, name = "shortcut", rank = 1, origin = edit.stamp, fields = fields }
  let key = fs.epochs.Key { fs.publication.token edit.stamp, sha256 "Ben's report shortcut" }
  let save = fs.epochs.Save { epochs.genesis (), key, base, edit, 0, 1 }
  var remote = fs.Saved { }
  assert fs.epocharchive.receive (fs.epochwire.statement save facts) remote true == std.fs.Ok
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
  fsrefs.members (ref client) notes.info.blob 2 3 0 0
  receive 4
  assert sys.fs.backlinks.check ()
  fsrefs.members (ref client) notes.info.blob 0 0 0 0
  fsrefs.members (ref client) draft.info.blob 2 0 0 0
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
  approve ()
  let denied = open fs.WRITE restored.info.revision
  assert denied.status == fs.Ok && (close denied.file 94).status == fs.Denied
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
  use std.fs sys.fs.epocharchive
  let _, boot = endpoint sys.fs.Mount
  var m = try recv boot
  assert sys.fs.mount m == fs.Ok
  fsresolver.epochs.authorhistory ()
  let tx, requests = channel fs.Request 1
  let answers, rx = channel fs.Reply 1
  let done, retired = channel int 1
  let port = fs.Attach { rx = requests, tx = answers, scope = 1 }
  let worker = go sys.fs.serve 0 9001 port fs.Ok sys.fs.shared.Client { } false done
  client = fs.Session { Some tx, Some rx, false }
  let phase = m.first
  if phase == 9 then {
    seed ()
  } else if phase == 10 then {
    seed ()
    let edit = open fs.WRITE (fs.any ())
    assert edit.status == fs.Ok
    receive 4
    receive 3
    receive 2
    fenced ()
    invalidsuccessor ()
    assert (close edit.file 90).status == fs.Conflict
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
    assert sys.fs.history.len == 3 && sys.fs.projection.check ()
  } else if phase == 21 then {
    assert sys.fs.history.len == 3 && epocharchive.records.len == 3
    receive 3
    assert sys.fs.history.len == 3
    receive 4
    checkfinal 4
  } else if phase == 22 then {
    checkfinal 4
  } else if phase == 40 then {
    var bytes = event 1
    bytes[7] = 50
    assert epocharchive.storeevent bytes epocharchive.Receipt { } 2 == fs.Ok
    print "epoch: installed unknown record version\n"
  } else if phase == 30 then {
    withdrawal ()
  } else panic "unknown epoch fixture"
  client = fs.Session { }
  assert try recv retired == 0 && try await worker == 0
  sys.fs.sessions m fs.Ok
}

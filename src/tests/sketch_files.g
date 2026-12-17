-- tests/sketch-files.py runs this caller with a real offline Source pin.
-- This fixture installs exactly one opener from the tree it was built
-- with. Read that pin independently of both the file and the moving ref.
global opener arr 32 byte

fn installed state ref sys.gateway.State -> arr 32 byte = {
  let q = std.gateway.AskSource { kind = std.gateway.MsgSource, op = std.gateway.SourceInstalled }
  var out = sys.gateway.Output { }
  let r = sys.gateway.service.source.call state out (encode q)[8..1384]
  let suffix = " sketch.open_file\n"
  assert r.status == 0 && int r.bytes == 72 + suffix.len
  let answer = state.service.answers.ready
  var reply = try answer
  assert std.ap.equal reply.bytes[72..72 + suffix.len] suffix
  let hash = sys.home.look.unhex reply.bytes[8..72]
  state.service.answers.ready = Some reply
  hash
}

fn choose s ref std.fs.Session, path str -> std.fs.Status, std.session.Record = {
  let status, r = std.session.open s path
  if status == std.fs.Ok && !std.ap.equal r.entry opener then return std.fs.Unavailable, std.session.Record { }
  status, r
}

fn opened s ref std.fs.Session, path str -> std.session.Record = {
  let status, r = choose s path
  assert status == std.fs.Ok
  r
}

fn owner root ref std.fs.Root, r std.session.Record -> sketch.file.Owner = {
  let status, o = sketch.file.start (fs_namespace.delegated root r.target.file) r
  assert status == std.fs.Ok
  try o
}

fn line i int, ink byte -> sketch.drawing.Stroke = sketch.drawing.Stroke { u16 (i % 512), u16 (i / 512), u16 ((i + 1) % 512), u16 (i / 512), 3, ink }

fn replay o ref sketch.file.Owner, count int, ink byte = {
  var d = sketch.drawing.open (ref o.book) false
  var n = 0
  loop {
    let batch = try recv d.updates
    for s in batch {
      let expected = line n (if n == 0 && ink == 3 then 1 else ink)
      assert std.ap.equal (encode s) (encode expected)
      n = n + 1
    }
    if batch.len < sketch.drawing.BATCH then break
  }
  assert n == count
}

fn lift o ref sketch.file.Owner, count int, status std.fs.Status -> sketch.file.Saved = {
  try send o.book.edit sketch.drawing.Lift
  let report = sketch.file.check o None
  assert report.live == count && report.status == status
  if status == std.fs.Ok then assert report.saved.count == count
  report.saved
}

fn close o sketch.file.Owner = {
  var service = o
  let child = service.service
  drop service
  assert try await try child == 0
}

-- For the power cut, signal on receiving SYNC after the acknowledged
-- PUT. For receipt recovery let the service commit and lose its reply.
fn interrupt grant std.fs.Session, requests rchan std.fs.Request, answers wchan std.fs.Reply, cut bool = {
  var s = grant
  for q in requests {
    use std.fs
    let closing = q.op == fs.CLOSE && q.mode == fs.SYNC
    if cut && closing then print "named: publishing\n"
    let r = fs.call (ref s) q
    assert r.status == fs.Ok
    if !cut && closing then return
    try send answers r
  }
}

fn drawings root ref std.fs.Root, s ref std.fs.Session, entry arr 32 byte = {
  use std.fs sketch.drawing sketch.file
  let a, cove = std.session.create s "Drawings/Cypress Cove" entry (std.session.request ())
  let proxy, incoming = channel fs.Request 1
  let output, replies = channel fs.Reply 1
  let _ = spawn coro interrupt (fs_client.connected root) incoming output false
  var session = fs.Session { Some proxy, Some replies, false }
  let id = std.session.request ()
  let b, _ = std.session.create (ref session) "Drawings/Summer House" entry id
  assert a == fs.Ok && b == fs.Offline
  let receipt = fs.recover s id
  let house = opened s "Drawings/Summer House"
  assert receipt.status == fs.Ok && receipt.info.file == house.target.file && fs.same receipt.info.revision house.revision
  assert cove.target.file != house.target.file
  let again, _ = std.session.create s "Drawings/Summer House" entry (std.session.request ())
  assert again == fs.Occupied
  var scoped = fs_namespace.delegated root cove.target.file
  assert (fs.replace scoped house.target house.revision).status == fs.Missing
  assert (fs.replace scoped cove.target (fs.any ())).status == fs.Invalid
  var foreign = cove.target
  foreign.filesystem[0] = 2
  assert (fs.replace scoped foreign cove.revision).status == fs.CrossFilesystem
  drop scoped
  var first = owner root cove
  var other = owner root house
  var stalled = drawing.open (ref first.book) false
  try send first.book.edit drawing.Line { line 0 1 }
  assert (try recv stalled.updates).len == 0
  try send other.book.edit drawing.Line { line 0 2 }
  assert fs.same (opened s "Drawings/Cypress Cove").revision cove.revision
  let committed = lift (ref first) 1 fs.Ok
  assert (try recv stalled.updates).len == 1
  let _ = lift (ref other) 1 fs.Ok
  close first
  close other
  let folder = fs_moves.reader s "Drawings"
  let original = fs_moves.reader s "Drawings/Cypress Cove"
  let alias = fs_aliases.metadata s "Desktop/Cypress" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target original.info) 1
  assert (fs.replace s (fs_aliases.reference alias) committed.revision).status == fs.Conflict
  let moved = fs.move s original folder "Cove" fs.EXCLUSIVE (fs_client.id 2)
  assert moved.status == fs.Ok && moved.info.file == cove.target.file
  fs_namespace.release s original.file
  let shortcut = opened s "Desktop/Cypress"
  assert shortcut.target.file == cove.target.file && fs.same shortcut.revision moved.info.revision
  var stalechoice = cove
  stalechoice.revision = committed.revision
  let stale, _ = file.start (fs_namespace.delegated root cove.target.file) stalechoice
  assert stale == fs.Conflict
  let current = fs_moves.reader s "Drawings/Cove"
  let duplicate = fs_copy.cp s current folder "Private" fs.EXCLUSIVE 3
  assert duplicate.file != shortcut.target.file
  fs_namespace.release s current.file
  fs_namespace.release s folder.file
  var editor = owner root shortcut
  var rival = owner root shortcut
  try send editor.book.edit drawing.Line { line 1 1 }
  let inprogress = fs.replace s shortcut.target shortcut.revision
  assert inprogress.status == fs.Ok
  let saved = lift (ref editor) 2 fs.Ok
  assert (fs.close s inprogress.file fs.SYNC (fs_client.id 4)).status == fs.Conflict
  try send rival.book.edit drawing.Line { line 1 3 }
  let refused = lift (ref rival) 2 fs.Conflict
  assert fs.same refused.revision shortcut.revision
  replay (ref rival) 2 3
  close rival
  close editor
  assert fs.same (opened s "Drawings/Cove").revision saved.revision
  let private = opened s "Drawings/Private"
  assert private.target.file == duplicate.file
  let denied, viewonly = file.start (saved_program.readonly root duplicate.file) private
  assert denied == fs.Ok
  var experiment = try viewonly
  try send experiment.book.edit drawing.Line { line 1 3 }
  let unchanged = lift (ref experiment) 2 fs.Denied
  assert unchanged.count == 1 && fs.same (opened s "Drawings/Private").revision private.revision
  let tx, requests = channel fs.Request 1
  let answers, rx = channel fs.Reply 1
  let _ = spawn coro interrupt (fs_namespace.delegated root duplicate.file) requests answers false
  let unknown = file.check (ref experiment) (Some fs.Session { Some tx, Some rx, false })
  assert unknown.status == fs.Offline && unknown.saved.count == 1
  let published = opened s "Drawings/Private"
  assert !fs.same published.revision private.revision
  let retry = file.check (ref experiment) (Some (fs_namespace.delegated root duplicate.file))
  assert retry.status == fs.Ok && retry.saved.count == 2
  assert fs.same published.revision retry.saved.revision
  close experiment
  print "named: alias, rename, duplicate, stale owner and retry passed\n"
}

-- Discovery accepts arbitrary program bytes. Only Sketch may reject
-- the drawing, and rejection must leave the selected revision intact.
fn malformed root ref std.fs.Root, s ref std.fs.Session, entry arr 32 byte = {
  use std.fs std.session sketch.file
  let status, record = session.create s "Bad" entry (session.request ())
  assert status == fs.Ok
  var bytes = arr 44 byte
  store bytes 0 sys.saved_program.Record { 1, entry }
  bytes[33] = 1
  fs_client.body s "Bad" bytes[0..33]
  let wrong, _ = sys.saved_program.read s record.target
  assert wrong == fs.Invalid
  var changed = record
  changed.entry[0] = changed.entry[0] ^ 1
  let mismatch, _ = file.start (fs_namespace.delegated root record.target.file) changed
  assert mismatch == fs.Conflict
  store bytes 34 sketch.drawing.Stroke { ink = 8 }
  for i in 0..3 {
    let n = if i == 0 then 44 else if i == 1 then 43 else 34
    if i == 2 then bytes[33] = 2
    let bad = fs_client.save s "Bad" bytes[0..n] (u64 (10 + i))
    let selected = opened s "Bad"
    assert std.ap.equal selected.entry entry
    let rejected, _ = file.start (fs_namespace.delegated root record.target.file) selected
    assert rejected == fs.Invalid && fs.same bad.revision (opened s "Bad").revision
  }
  for i in 0..3 {
    if i == 1 then bytes[0] = 2
    if i == 2 then store bytes 0 session.Prefix { 1, arr 32 byte }
    fs_client.save s "Bad" bytes[0..(if i == 0 then 32 else 34)] (u64 (14 + i))
    let invalid, _ = session.open s "Bad"
    assert invalid == fs.Invalid
  }
  print "named: prefix discovery and private drawing validation passed\n"
}

fn measure root ref std.fs.Root, s ref std.fs.Session, entry arr 32 byte = {
  use sketch.drawing std.fs sketch.file
  let status, r = std.session.create s "Measure" entry (std.session.request ())
  assert status == fs.Ok
  var o = owner root r
  var n = 0
  for start in 0..2 {
    let base = if start == 0 then 0 else drawing.LIMIT - 256
    while n < base {
      try send o.book.edit drawing.Line { line n 4 }
      n = n + 1
    }
    for _ in 0..8 {
      for _ in 0..16 {
        try send o.book.edit drawing.Line { line n 4 }
        n = n + 1
      }
      let t = cpuTicks ()
      let saved = lift (ref o) n fs.Ok
      let us = sketch_history.us (cpuTicks () - t)
      let held = fs_moves.reader s "Measure"
      let bytes = load int held.info.descriptor 8
      assert bytes == 34 + n * 10 && fs.same saved.revision held.info.revision
      fs_namespace.release s held.file
      print "named: " n " segments " bytes " bytes " us " us\n"
    }
  }
  let previous = file.check (ref o) (Some (saved_program.readonly root r.target.file))
  assert previous.status == fs.Ok
  while n < drawing.LIMIT {
    try send o.book.edit drawing.Line { line n 4 }
    n = n + 1
  }
  let denied = file.check (ref o) None
  assert denied.status == fs.Denied && denied.live == drawing.LIMIT && denied.saved.count == previous.saved.count
  let full = file.check (ref o) (Some (fs_namespace.delegated root r.target.file))
  assert full.status == fs.Ok && full.saved.count == drawing.LIMIT
  assert !send o.book.edit drawing.Line { line 0 4 }
  close o
}

fn pin state ref sys.gateway.State, hash arr 32 byte, op std.gateway.SourceOp = {
  var q = std.gateway.AskSource { kind = std.gateway.MsgSource, op = op }
  assert std.gateway.address (ref q) "" (sys.fs.shared.hex hash) "" ""
  var out = sys.gateway.Output { }
  assert (sys.gateway.service.source.call state out (encode q)[8..1384]).status == 0
}

fn exercise state ref sys.gateway.State = {
  use std.fs std.session std.ap sketch.file
  let current = saved_program.fixture state "sketch.open_file"
  let tx, rx = channel fs.Attach 1
  let _ = try spawn cell saved_program.mount "drawings" rx 1 100
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  let status, cove = session.open (ref s) "Drawings/Cove"
  if status == fs.Missing then {
    pin state current std.gateway.SourceOnDemand
    pin state current std.gateway.SourceAdd
    opener = installed state
    assert ap.equal opener current
    let other = saved_program.fixture state "sketch.main"
    let made, foreign = session.create (ref s) "Other" other (session.request ())
    assert made == fs.Ok
    let refused, _ = choose (ref s) "Other"
    let found, unchanged = session.open (ref s) "Other"
    assert refused == fs.Unavailable && found == fs.Ok && fs.same unchanged.revision foreign.revision
    drawings (ref root) (ref s) current
    malformed (ref root) (ref s) current
    measure (ref root) (ref s) current
    let created, _ = session.create (ref s) "Interrupt" current (session.request ())
    assert created == fs.Ok
    print "named: saved\n"
    return
  }
  opener = installed state
  assert status == fs.Ok && ap.equal opener cove.entry && !ap.equal current cove.entry
  let alias = opened (ref s) "Desktop/Cypress"
  assert alias.target.file == cove.target.file && fs.same alias.revision cove.revision
  let house = opened (ref s) "Drawings/Summer House"
  let private = opened (ref s) "Drawings/Private"
  assert ap.equal cove.entry house.entry && ap.equal cove.entry private.entry
  var a = owner (ref root) alias
  var b = owner (ref root) house
  replay (ref a) 2 1
  replay (ref b) 1 2
  close a
  close b
  var c = owner (ref root) private
  replay (ref c) 2 3
  close c
  var full = owner (ref root) (opened (ref s) "Measure")
  replay (ref full) sketch.drawing.LIMIT 4
  close full
  print "named: reopened "
  blobs.hex cove.entry
  print "\n"
  let interrupted = opened (ref s) "Interrupt"
  assert ap.equal cove.entry interrupted.entry
  let tx2, requests = channel fs.Request 1
  let answers, rx2 = channel fs.Reply 1
  let _ = spawn coro interrupt (fs_namespace.delegated (ref root) interrupted.target.file) requests answers true
  let started, service = file.start fs.Session { Some tx2, Some rx2, false } interrupted
  assert started == fs.Ok
  var pending = try service
  let recovered = file.check (ref pending) None
  assert recovered.status == fs.Ok && (recovered.live == 0 || recovered.live == 65000)
  replay (ref pending) recovered.live 5
  print "named: recovered " recovered.live "\n"
  if recovered.live == 0 then {
    for i in 0..65000 { try send pending.book.edit sketch.drawing.Line { line i 5 } }
    let _ = lift (ref pending) 65000 fs.Ok
  }
  close pending
}

fn main initial rchan sys.gateway.Boot = {
  var boots = initial
  assert std.mailbox.padded boots 384 (u32 sys.BootExited)
  var state = sys.gateway.State { sourceCell = -1, boots = clone boots }
  for message in boots {
    var b = message
    let portgrant = b.port
    if b.kind == 7 then {
      state.inspect.instance = b.instance
    } else if b.kind == u32 sys.BootInit then {
      let tx, rx = std.mailbox.packets (try portgrant)
      var checked = rx
      assert std.mailbox.valid checked
      state.service.initTx = Some tx
      state.service.initRx = Some checked
    } else if b.kind == u32 sys.BootSource then {
      sys.gateway.sourceport (ref state) (try portgrant)
      state.sourceCell = int b.cell
    } else if b.kind == u32 sys.BootAgent then {
      exercise (ref state)
      let tx, rx = std.mailbox.split arr byte (try portgrant)
      var port = sys.gateway.Output { channel = Some tx }
      sys.gateway.run state port (Some rx)
      return
    }
  }
}

-- Disposable launcher for tests/branch-identity.py. Only this launcher sees
-- link bytes. Filesystem cells and editors speak their ordinary protocols.
type Follow = rec filesystem arr 16 byte, branch arr 16 byte
type Exact = rec filesystem arr 16 byte, revision arr 32 byte
type Directory = rec stage int, branch arr 16 byte, name arr 16 byte, base arr 32 byte
type View = rec branch arr 16 byte, revision arr 32 byte, root opt std.fs.Root
type Pick = rec view int, file int

const MAIN int = 0
const DRAFT int = 1
const PIN int = 2

global project arr 16 byte = try decode arr 16 byte "identity-project"
global original arr 16 byte = try decode arr 16 byte "original-branch1"
global replacement arr 16 byte = try decode arr 16 byte "replaced-branch2"
global views arr 3 View
global cache arr byte
global searches int
global probes int
global lookups int

-- A length-delimited field distinguishes the two explicit selectors.
-- A namespace is a full digest of the same selector, cached on admission.
fn selector i int -> arr byte = {
  let v = ref views[i]
  if i == PIN then return encode Exact { project, v.revision }
  encode Follow { project, v.branch }
}

fn prefix i int -> arr byte = if cache.len == 0 then selector i else copy cache[i * 32..i * 32 + 32]

fn link i int, file int -> buffer 56 byte = pack (prefix i) file

fn pack selected str, file int -> buffer 56 byte = {
  var out = buffer 56 byte
  for b in selected { push out b }
  for b in encode file { push out b }
  out
}

-- Only search roots supplied to this launcher. An unmounted or withdrawn
-- view is indistinguishable from one that never existed.
fn route bytes slice byte -> std.fs.Status, Pick = {
  use std.fs
  if bytes.len != 40 && (cache.len != 0 || bytes.len != 56) then return fs.Invalid, Pick { }
  let n = bytes.len - 8
  let file = load int bytes n
  if file < 1 then return fs.Invalid, Pick { }
  searches = searches + 1
  for i in 0..views.len {
    probes = probes + 1
    if views[i].root then if std.ap.equal (prefix i) bytes[0..n] then return fs.Ok, Pick { i, file }
  }
  fs.Missing, Pick { }
}

fn resolve bytes slice byte -> Pick = {
  let status, p = route bytes
  assert status == std.fs.Ok
  p
}

fn absent bytes slice byte = {
  let status, _ = route bytes
  assert status == std.fs.Missing
}

fn root i int -> std.fs.Root = {
  let v = ref views[i]
  let held = v.root
  var r = try held
  views[i].root = Some std.fs.Root { clone r.tx }
  r
}

fn read p Pick -> std.fs.Session, std.fs.Result = {
  var r = root p.view
  var s = fs_client.connected (ref r)
  lookups = lookups + 1
  let f = std.fs.lookup s p.file
  assert f.status == std.fs.Ok && std.ap.equal f.info.filesystem project
  s, f
}

-- Test the boundary at which an alias becomes an owner key. Recheck
-- before reuse too, as Home can yield while preparing an opener.
type Choice = rec key buffer 56 byte, record std.session.Record
global owners arr 2 opt sketch.file.Owner
global keys arr 2 arr 40 byte
global starts int

fn choose bytes slice byte -> Choice = inspect (resolve bytes)

fn inspect p Pick -> Choice = {
  let grant, file = read p
  var s = grant
  let status, record = std.session.inspect (ref s) file
  fs_namespace.release (ref s) file.file
  assert status == std.fs.Ok && std.ap.equal record.entry (sourceof sketch.open_file)
  Choice { link p.view record.target.file, record }
}

fn attach bytes slice byte, expected Choice -> std.fs.Status, int = {
  use std.fs
  let status, p = route bytes
  if status != fs.Ok then return status, -1
  if p.view == PIN then return fs.Denied, -1
  let fresh = inspect p
  if !std.ap.equal fresh.key expected.key || !sys.home.drawings.matches fresh.record expected.record then return fs.Conflict, -1
  for i in 0..starts {
    if !std.ap.equal keys[i] fresh.key then continue
    let held = take i
    var live = try held
    let report = sketch.file.check (ref live) None
    owners[i] = Some live
    if report.status != fs.Ok then return report.status, -1
    if !fs.same report.saved.revision fresh.record.revision then return fs.Conflict, -1
    return fs.Ok, i
  }
  assert starts < owners.len
  var r = root p.view
  let opened, o = sketch.file.start (fs_namespace.delegated (ref r) fresh.record.target.file) fresh.record
  assert opened == fs.Ok
  let i = starts
  starts = starts + 1
  keys[i] = try decode arr 40 byte fresh.key
  owners[i] = o
  fs.Ok, i
}

fn take i int -> opt sketch.file.Owner = {
  let table = ref owners
  table[i]
}

fn join bytes slice byte, second bool -> int, sketch.drawing.Drawing = {
  let status, i = attach bytes (choose bytes)
  assert status == std.fs.Ok
  let held = take i
  var o = try held
  let stream = sketch.drawing.open (ref o.book) second
  owners[i] = Some o
  i, stream
}

-- Each sys.fs writer needs a private record archive. Copy the tiny seed
-- records once across that boundary, including Sketch's non-inline blob.
-- The descriptor witnesses the same prefix in all three replicas.
type Item = rec key std.fs.Digest, data buffer 3000 byte

-- The local branches below (GRDNBRN1) can only be made from a project whose
-- first saves are from before every project had Main.
fn older = {
  use sys.fs
  fs.collection.retract 0 0
  fs.collection.active = false
  fs.views.remount ()
}

fn transfer out wchan Item, key std.fs.Digest = {
  var item = Item { key = key }
  var bytes = arr 3000 byte
  let n = recordread key 0 bytes[0..0]
  assert n > 0 && n <= bytes.len && recordread key 0 bytes[0..n] == n
  for b in bytes[0..n] { push item.data b }
  try send out item
}

fn replica supplied sys.fs.Mount, records rchan Item, id arr 16 byte, mode int, forks bool, ready wchan sys.fs.branch.Descriptor = {
  use sys.fs sys.fs.branch
  for item in records {
    assert fs.membership.journal.write item.key item.data true == std.fs.Ok
  }
  var m = supplied
  if !forks then branch.id = id
  branch.mode = mode
  assert fs.restore m std.fs.Ok == std.fs.Ok
  if forks then tests.fs_prefix_fork.create m id
  try send ready branch.selected
  fs.sessions m std.fs.Ok
}

fn replicate i int, d Directory, descriptor sys.fs.branch.Descriptor -> sys.fs.branch.Descriptor, cell = {
  use sys.fs sys.fs.branch
  let tx, rx = channel std.fs.Attach 1
  let out, input = channel Item 1
  let ready, answer = channel branch.Descriptor 1
  let first = 100 + d.stage * 10
  var m = fs.Mount { root = rx, filesystem = project, error = fs.MOUNT_PROJECT, first = first, last = first + 9 }
  m.epoch[0] = u64 first
  let forks = d.stage == 0 || d.stage == 2
  let worker = if i == PIN then try spawn cell replica "fixed" m input original branch.BASE false ready else try spawn cell replica "draft" m input d.branch branch.REOPEN forks ready
  var port = out
  if d.stage == 0 then {
    for j in 0..fs.history.len {
      transfer (clone port) (fs.physicalkey (j + 1))
      let saved = ref fs.history[j]
      if saved.bodyoffset == 0 && std.fs.hasblob saved.info then transfer (clone port) saved.info.blob
    }
    if i == PIN then {
      var entry = Item { key = branch.key original 0 }
      for b in encode descriptor { push entry.data b }
      try send port entry
    }
  }
  drop port
  let verified = try recv answer
  assert std.ap.equal verified.digest d.base && std.ap.equal verified.filesystem project
  views[i].root = Some std.fs.Root { tx }
  verified, worker
}

fn serve supplied sys.fs.Mount -> int = {
  var m = supplied
  sys.fs.sessions m std.fs.Ok
  0
}

-- Give the two text editors their own document globals. Both hold dirty
-- input before either is allowed to save.
fn editor grant std.fs.Session, target std.fs.FileRef, draft bool, goahead rchan bool, events wchan std.fs.Token = {
  use sys.text_editor.document std.fs
  var s = grant
  let text = if draft then "Draft" else "Main"
  document.target = target
  assert document.refresh (ref s) == fs.Ok && std.ap.equal document.saved "seed"
  assert std.ui.set (ref document.field) document.text text && document.dirty ()
  try send events document.revision
  assert try recv goahead
  assert document.save (ref s) == fs.Ok && !document.dirty ()
  try send events document.revision
}

-- Split std.fs.wait at the send so both calls are outstanding before
-- either editor saves. Each private session has exactly one caller.
fn watch r ref std.fs.Root, target std.fs.FileRef, seen std.fs.Token -> std.fs.Session = {
  use std.fs
  var s = fs_wait.reading r target.file
  let port = s.tx
  let tx = try port
  try send tx fs.Request { op = fs.WAIT, filesystem = target.filesystem, offset = target.file, expected = seen }
  s.tx = Some tx
  s
}

fn woke grant std.fs.Session, id int -> std.fs.Token = {
  use std.fs
  var s = grant
  let answer = s.rx
  let rx = try answer
  let reply = try recv rx
  assert reply.status == fs.Ok
  s.rx = Some rx
  let f = fs.lookup s id
  assert f.status == fs.Ok && f.info.file == id
  fs_namespace.release (ref s) f.file
  f.info.revision
}

fn text bytes slice byte, value str -> std.fs.FileInfo = {
  let p = resolve bytes
  let grant, f = read p
  var s = grant
  assert f.info.file == p.file
  fs_client.reads (ref s) f.file value
  fs_namespace.release (ref s) f.file
  f.info
}

fn edittext mainlink slice byte, draftlink slice byte = {
  use std.fs
  let a = text mainlink "seed"
  let b = text draftlink "seed"
  let target = fs_aliases.reference a
  assert std.ap.equal (encode target) (encode (fs_aliases.reference b)) && fs.same a.revision b.revision
  var m = root (resolve mainlink).view
  var d = root (resolve draftlink).view
  let nextm, gom = channel bool
  let nextd, god = channel bool
  let em, mstate = channel fs.Token
  let ed, dstate = channel fs.Token
  let left = try spawn cell editor (fs_namespace.delegated (ref m) target.file) target false gom em
  let right = try spawn cell editor (fs_namespace.delegated (ref d) target.file) target true god ed
  assert fs.same (try recv mstate) a.revision && fs.same (try recv dstate) b.revision
  var me = watch (ref m) target a.revision
  var de = watch (ref d) target b.revision
  try send nextm true
  assert fs.same (woke me target.file) (try recv mstate)
  assert fs.same (text draftlink "seed").revision b.revision
  select {
    recv de.rx _ => panic "Main woke Draft"
    default => { }
  }
  try send nextd true
  assert fs.same (woke de target.file) (try recv dstate)
  assert !fs.same (text mainlink "Main").revision (text draftlink "Draft").revision
  try await left
  try await right
}

fn seed s ref std.fs.Session, r ref std.fs.Root, view std.fs.Digest = {
  use std.fs std.session sketch.drawing
  let status, selected = session.create s "Cove" (sourceof sketch.open_file) (session.request ())
  assert status == fs.Ok
  let first = selected.target.file
  let granted, grant = fs.connect r fs.Ordinary view first
  assert granted == fs.Ok
  let started, owner = sketch.file.start (try grant) selected
  assert started == fs.Ok
  var o = try owner
  try send o.book.edit drawing.Line { sketch_files.line 0 1 }
  let _ = sketch_files.lift (ref o) 1 fs.Ok
  sketch_files.close o
  assert (fs_client.save s "Note" "seed" 1).file == first + 1
  for i in 0..2 {
    let path = if i == 0 then "First" else "Second"
    let alias = fs_aliases.metadata s path (fs.WRITE + fs.EXCLUSIVE) (fs.Alias { Some selected.target }) (u64 (2 + i))
    assert alias.file == first + 2 + i
  }
}

fn preview bytes slice byte, note slice byte = {
  use std.fs
  let p = resolve bytes
  assert p.view == PIN
  let grant, f = read p
  var s = grant
  let chosen = choose bytes
  var paper = buffer sketch.drawing.Stroke
  assert sketch.file.restore (ref s) f chosen.record (ref paper) == fs.Ok
  assert paper.len == 1 && paper[0].ink == 1
  fs_namespace.release (ref s) f.file
  let refused, _ = attach bytes chosen
  assert refused == fs.Denied
  assert (fs.replace (ref s) chosen.record.target chosen.record.revision).status == fs.Denied
  let info = text note "seed"
  assert fs.wait (ref s) (fs_aliases.reference info) info.revision == fs.Denied
  assert (fs.open (ref s) "Note" fs.WRITE (fs.any ())).status == fs.Denied
}

fn drawings stage int, a slice byte, b slice byte = {
  use std.fs sketch.drawing
  let main = choose a
  let draft = choose b
  assert std.ap.equal (encode main.record.target) (encode draft.record.target)
  assert !std.ap.equal main.key draft.key
  if stage == 0 then {
    -- Even an identical inherited token and opener cannot authorize a
    -- delayed open to proceed on a different selection.
    assert sys.home.drawings.matches main.record draft.record
    let wrong, _ = attach b main
    assert wrong == fs.Conflict
  }
  let left, x = join (link MAIN 4) false
  let right, y = join (link DRAFT 4) false
  let again, xx = join (link MAIN 5) true
  let other, yy = join (link DRAFT 5) true
  assert left == again && right == other && left != right && starts == 2
  var m = x
  var d = y
  var m2 = xx
  var d2 = yy
  let ml = try recv m.updates
  let dl = try recv d.updates
  assert std.ap.equal (encode ml) (encode (try recv m2.updates))
  assert std.ap.equal (encode dl) (encode (try recv d2.updates))
  assert ml[0].ink == 1 && dl[0].ink == 1
  if stage > 0 then {
    assert ml.len == 2 && ml[1].ink == 2
    if stage == 1 then assert dl.len == 2 && dl[1].ink == 3 else assert dl.len == 1
    return
  }
  assert ml.len == 1 && dl.len == 1
  var mr = root MAIN
  var dr = root DRAFT
  var me = watch (ref mr) main.record.target main.record.revision
  var de = watch (ref dr) draft.record.target draft.record.revision
  try send m.edit drawing.Line { sketch_files.line 1 2 }
  try send d.edit drawing.Line { sketch_files.line 1 3 }
  assert (try recv m2.updates)[0].ink == 2 && (try recv d2.updates)[0].ink == 3
  assert fs.same (choose a).record.revision main.record.revision
  let held = take right
  var o = try held
  let saved = sketch_files.lift (ref o) 2 fs.Ok
  owners[right] = Some o
  assert fs.same (woke de 2) saved.revision
  assert fs.same (choose b).record.revision saved.revision
  let stale, _ = attach b draft
  assert stale == fs.Conflict
  select {
    recv me.rx _ => panic "Draft woke Main"
    default => { }
  }
  let heldmain = take left
  var live = try heldmain
  let changed = sketch_files.lift (ref live) 2 fs.Ok
  owners[left] = Some live
  assert fs.same (woke me 2) changed.revision && !fs.same changed.revision saved.revision
}

fn bookmark name str, stage int, view int, file int -> buffer 56 byte = {
  let key = sha256 name
  if stage == 0 then assert sys.fs.membership.journal.write key (link view file) true == std.fs.Ok
  var bytes = arr 56 byte
  let n = recordread key 0 bytes[0..0]
  assert (n == 40 || n == 56) && recordread key 0 bytes[0..n] == n
  var result = buffer 56 byte
  for b in bytes[0..n] { push result b }
  result
}

-- The other root issues the same number and has a Main too. Its link
-- cannot pick our Main even when this caller holds only our three views.
fn collision s ref std.fs.Session = {
  use std.fs
  let tx, rx = channel fs.Attach 1
  let out, input = channel Item 1
  drop out
  let ready, answer = channel sys.fs.branch.Descriptor 1
  var m = sys.fs.Mount { root = rx, first = 2, last = 2, error = sys.fs.MOUNT_PROJECT }
  m.filesystem[0] = 9
  m.epoch[0] = 2
  let worker = try spawn cell replica "other" m input (arr 16 byte) sys.fs.branch.REOPEN false ready
  let _ = try recv answer
  var r = fs.Root { tx }
  var other = fs_client.connected (ref r)
  let twin = fs_client.save (ref other) "Cove" "foreign" 1
  assert twin.file == 2 && !std.ap.equal twin.filesystem project
  let target = fs_aliases.reference twin
  assert (fs.replace s target twin.revision).status == fs.CrossFilesystem
  let local = encode Follow { filesystem = twin.filesystem }
  let id = if cache.len == 0 then local else encode (sha256 local)
  absent (pack id twin.file)
  drop worker
}

fn exercise d ref Directory, s ref std.fs.Session = {
  use std.fs
  let a = bookmark "main drawing" d.stage MAIN 2
  let b = bookmark "draft drawing" d.stage DRAFT 2
  let c = bookmark "fixed drawing" d.stage PIN 2
  let ma = bookmark "main text" d.stage MAIN 3
  let db = bookmark "draft text" d.stage DRAFT 3
  let pc = bookmark "fixed text" d.stage PIN 3
  let alias = bookmark "draft alias" d.stage DRAFT 4
  if d.stage >= 2 then {
    absent b
    absent db
    absent alias
    assert std.ap.equal d.branch replacement
  } else assert std.ap.equal d.branch original
  let current = if d.stage >= 2 then link DRAFT 2 else b
  let note = if d.stage >= 2 then link DRAFT 3 else db
  searches = 0
  probes = 0
  lookups = 0
  let _ = choose a
  let _ = choose current
  let _ = choose c
  assert searches == 3 && probes == 6 && lookups == 3
  assert a.len == 40 && c.len == (if cache.len == 0 then 56 else 40)
  assert (encode keys).len == 80 && (encode fs.FileRef { }).len == 24
  print "identity: FileRef " (encode fs.FileRef { }).len " follow " a.len " exact " c.len " cache " cache.len " two owners " (encode keys).len " bytes\n"
  print "identity: three opens " searches " routes " probes " probes " lookups " file lookups\n"
  preview c pc
  drawings d.stage a current
  var r = root DRAFT
  var branch = fs_client.connected (ref r)
  if d.stage == 0 then {
    let before = choose alias
    let old = fs_moves.reader (ref branch) "Cove"
    let folder = fs.lookup (ref branch) 1
    let moved = fs.move (ref branch) old folder "Bay" fs.EXCLUSIVE (fs_client.id 10)
    assert moved.status == fs.Ok && moved.info.file == 2
    fs_namespace.release (ref branch) old.file
    fs_namespace.release (ref branch) folder.file
    let stale, _ = attach alias before
    assert stale == fs.Conflict
    let behind, _ = attach alias (choose alias)
    assert behind == fs.Conflict
    d.name = try decode arr 16 byte "renamed proposal"
    assert std.ap.equal (choose alias).key (choose b).key
    edittext ma db
    let first = fs_client.save s "offline" "left" 11
    let second = fs_client.save (ref branch) "offline" "right" 11
    assert first.file == 6 && second.file == 100
    assert (fs.lookup s second.file).status == fs.Missing && (fs.lookup (ref branch) first.file).status == fs.Missing
  }
  let _ = text ma "Main"
  let _ = text note (if d.stage >= 2 then "seed" else "Draft")
  if d.stage < 2 then {
    let _ = text (link MAIN 6) "left"
    let _ = text (link DRAFT 100) "right"
    assert (fs.open (ref branch) "Cove" fs.READ (fs.any ())).status == fs.Missing
    let renamed = fs_moves.reader (ref branch) "Bay"
    assert renamed.info.file == 2
    fs_namespace.release (ref branch) renamed.file
    assert std.ap.equal (choose alias).key (choose b).key
  }
  preview c pc
  -- A warm owner is no substitute for the missing destination grant.
  let choice = choose current
  let active = ref views[DRAFT]
  let grant = active.root
  let denied, _ = attach current choice
  assert denied == fs.Missing
  views[DRAFT].root = grant
  var narrow = fs_wait.reading (ref r) 3
  assert (fs.lookup (ref narrow) 4).status == fs.Missing
  for i in 0..starts {
    let held = take i
    sketch_files.close (try held)
  }
  if d.stage == 0 then collision s
  if d.stage == 1 then {
    -- Retire the selection. The next boot reuses only its display name.
    views[DRAFT].root = None
    absent b
    absent db
    d.branch = replacement
    preview c pc
  }
}

fn trial named bool = {
  use sys.fs
  -- Journal a new immutable directory record at the end of each boot.
  var d = Directory { branch = original, name = try decode arr 16 byte "working proposal" }
  for step in 1..5 {
    var bytes = arr 72 byte
    let n = recordread (sha256 (encode step)) 0 bytes
    if n == -66 then break
    assert n == bytes.len
    d = try decode Directory bytes
    assert d.stage == step
  }
  assert d.stage >= 0 && d.stage < 4
  if d.stage > 0 then assert std.ap.equal d.name "renamed proposal"
  let tx, rx = channel std.fs.Attach 1
  let first = 2 + d.stage * 10
  var m = fs.Mount { root = rx, filesystem = project, error = fs.MOUNT_PROJECT, first = first, last = first + 9 }
  m.epoch[0] = u64 first
  assert fs.restore m std.fs.Ok == std.fs.Ok
  if d.stage == 0 then older ()
  let worker = spawn coro serve m
  views[MAIN].root = Some std.fs.Root { tx }
  var r = root MAIN
  var s = fs_client.connected (ref r)
  if d.stage == 0 then {
    seed (ref s) (ref r) (arr 32 byte)
    let status, digest = fs.branch.prefix fs.history.len
    assert status == std.fs.Ok
    d.base = digest
  }
  let desc, draft = replicate DRAFT d { }
  let _, pin = replicate PIN d desc
  views[DRAFT].branch = d.branch
  views[PIN].revision = d.base
  if named then {
    var table = arr 3 arr 32 byte
    for i in 0..views.len { table[i] = sha256 (selector i) }
    cache = encode table
  }
  assert cache.len == (if named then 96 else 0)
  -- Keep the service alive until stopped, even after removing its route.
  let keeper = root DRAFT
  exercise (ref d) (ref s)
  d.stage = d.stage + 1
  assert fs.membership.journal.write (sha256 (encode d.stage)) (encode d) true == std.fs.Ok
  print "identity: passed " (d.stage - 1) "\n"
  drop draft
  drop keeper
  drop pin
  drop worker
}

fn explicit = trial false
fn named = trial true

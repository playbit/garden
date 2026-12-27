-- Launch the real Home with three views of one project, for
-- tests/home-views.py. The project is the one tests.branch_identity makes:
-- a drawing, a note and two aliases of the drawing. Until one filesystem
-- serves every branch each view needs a replica here. Home gets three
-- roots and cannot tell how they are kept.
type Supplied = rec name str, branch int, revision arr 32 byte, root std.fs.Root

fn project out wchan Supplied = {
  use sys.fs tests.branch_identity
  var d = branch_identity.Directory { branch = branch_identity.original }
  for step in 1..5 {
    var bytes = arr 72 byte
    let n = recordread (sha256 (encode step)) 0 bytes
    if n == -66 then break
    assert n == bytes.len
    d = try decode branch_identity.Directory bytes
  }
  assert d.stage < 4
  let tx, rx = channel std.fs.Attach 1
  let first = 2 + d.stage * 10
  var m = fs.Mount { root = rx, filesystem = branch_identity.project, error = fs.MOUNT_PROJECT, first = first, last = first + 9 }
  m.epoch[0] = u64 first
  assert fs.restore m std.fs.Ok == std.fs.Ok
  if d.stage == 0 then branch_identity.older ()
  let worker = spawn coro branch_identity.serve m
  branch_identity.views[branch_identity.MAIN].root = Some std.fs.Root { tx }
  var r = branch_identity.root branch_identity.MAIN
  var s = fs_client.connected (ref r)
  if d.stage == 0 then {
    branch_identity.seed (ref s) (ref r)
    let status, digest = fs.branch.prefix fs.history.len
    assert status == std.fs.Ok
    d.base = digest
  }
  let desc, draft = branch_identity.replicate branch_identity.DRAFT d { }
  let _, pin = branch_identity.replicate branch_identity.PIN d desc
  -- The second boot has renamed the branch. The third starts another one
  -- and gives it the first name.
  try send out Supplied { name = "Main", branch = 1, root = branch_identity.root branch_identity.MAIN }
  try send out Supplied { name = (if d.stage == 1 then "Harbour" else "Draft"), branch = (if d.stage < 2 then 2 else 3), root = branch_identity.root branch_identity.DRAFT }
  try send out Supplied { name = "Before the edit", revision = d.base, root = branch_identity.root branch_identity.PIN }
  d.stage = d.stage + 1
  if d.stage == 2 then d.branch = branch_identity.replacement
  assert fs.membership.journal.write (sha256 (encode d.stage)) (encode d) true == std.fs.Ok
  let _ = await worker
  let _ = await draft
  let _ = await pin
}

-- Hold every session long enough to select something else meanwhile. The
-- one numbered last also outlives the grant it was asked under. A drawing
-- asks for the folder, the file and its own grant, a preview for two.
type Slow = rec requests rchan std.fs.Attach, root wchan std.fs.Attach, view int, last int

fn slow start rchan Slow = {
  let held = try recv start
  let requests = clone held.requests
  let root = clone held.root
  var n = 0
  for request in requests {
    n = n + 1
    std.time.sleep 1sec
    if n == held.last then {
      sys.home.views.withdraw held.view
      print "views: withdrew " held.view "\n"
    }
    try send root request
  }
}

fn main boot rchan std.gateway.Boot = {
  use sys.home sys.home.views sys.home.drawings
  let out, supplied = channel Supplied 1
  let service = try spawn prog project "project" out
  let hold, held = channel Slow 2
  let _ = spawn coro slow (clone held)
  let _ = spawn coro slow held
  var third = false
  for i in 0..3 {
    var v = try recv supplied
    var root = std.fs.Root { clone v.root.tx }
    if i == 1 then third = v.branch == 3
    if i == 1 || third && i == 2 then {
      let tx, rx = channel std.fs.Attach 1
      try send hold Slow { rx, clone root.tx, i + 1, if third then 4 - i else 0 }
      root = std.fs.Root { tx }
    }
    let n = views.admit views.Selector { branch_identity.project, v.branch, v.revision } "Cove" v.name root
    assert n == i + 1
  }
  drawings.main boot
  drop service
}

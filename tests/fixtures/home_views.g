-- Launch the real Home with one project, for tests/home-views.py. The
-- project has a drawing, a note and two aliases of the drawing. Home gets
-- its root and does the rest: this file starts no branch that a person
-- would start. Anna, on her own session, saves on a branch of that name.

-- Every start of the project has file and writer IDs of its own.
fn started -> int = {
  var nothing = arr 8 byte
  for n in 0..16 {
    let key = sha256 (encode (7000 + n))
    if recordread key 0 nothing[0..0] == -66 then {
      assert recordstage 8 == 0 && recordwrite 0 "a start!" == 0 && recordfinish key >= 0
      return n
    }
  }
  panic "too many starts"
}

type Served = rec filesystem arr 16 byte, root rchan std.fs.Attach, stage wchan int

fn project start Served = {
  use sys.fs
  let n = started ()
  let first = 2 + 1000 * n
  var m = fs.Mount { root = clone start.root, filesystem = start.filesystem, error = fs.MOUNT_COLLECTION, first = first, last = first + 999 }
  m.epoch[0] = u64 (n + 1)
  let mounted = fs.restore m std.fs.Ok
  assert mounted == std.fs.Ok
  try send start.stage n
  fs.sessions m mounted
}

fn branch root ref std.fs.Root, name str -> int = {
  use std.fs
  var s = fs_client.connected root
  let f = fs.open (ref s) name fs.READ (fs.any ())
  if f.status == fs.Missing then return 0
  assert f.status == fs.Ok
  f.info.file
}

fn on root ref std.fs.Root, file int -> std.fs.Session = {
  let status, s = std.fs.branch root file
  assert status == std.fs.Ok
  try s
}

-- A project nobody saved in yet, which gives its first look no session.
fn refuse requests rchan std.fs.Attach, out wchan std.fs.Attach = {
  let gone = try recv requests
  drop gone
  print "views: refused the first look\n"
  for request in requests { try send out request }
}

type Person = rec root wchan std.fs.Attach, stage int, ready wchan bool

fn person start Person = {
  use std.fs
  var root = fs.Root { clone start.root }
  if start.stage == 0 then {
    let main = branch (ref root) "Main"
    var s = on (ref root) main
    branch_identity.seed (ref s) (ref root) (fs.branchview main)
  }
  try send start.ready true
  if start.stage != 0 then return
  loop {
    std.time.sleep 500ms
    let hers = branch (ref root) "Anna"
    if hers == 0 then continue
    var s = on (ref root) hers
    let _ = fs_client.save (ref s) "Forecast" "rain" 90
    return
  }
}

-- Hold every session on the branch called Draft long enough to select
-- something else meanwhile. In the third start its branch also closes
-- while a drawing is opened there: the folder and the file were answered,
-- the program's own session was not. A branch for a new conversation waits
-- as long, so that a person can take the prompt away.
fn slow requests rchan std.fs.Attach, out wchan std.fs.Attach, stage int = {
  var root = std.fs.Root { clone out }
  var n = 0
  for request in requests {
    if sys.home.projects.all[0].words.len > 0 then std.time.sleep 2sec
    if held request.blob then {
      std.time.sleep 1sec
      n = n + 1
      if stage == 2 && n == 3 then {
        var s = fs_client.connected (ref root)
        let f = std.fs.open (ref s) "Draft" std.fs.READ (std.fs.any ())
        assert (std.fs.delete (ref s) f.file (fs_client.id 91)).status == std.fs.Ok
        print "views: closed Draft\n"
      }
    }
    try send out request
  }
}

fn held blob std.fs.Digest -> bool = {
  use sys.home.views
  for v in views.PERSONAL + 1..views.all.len {
    if std.ap.equal (views.scope v) blob then return std.ap.equal views.all[v].name "Draft"
  }
  false
}

fn main boot rchan std.gateway.Boot = {
  let tx, rx = channel std.fs.Attach 1
  let out, stages = channel int 1
  let service = try spawn prog project "project" Served { try decode arr 16 byte "home-views-cove!", rx, out }
  let stage = try recv stages
  let done, ready = channel bool 1
  let anna = try spawn prog person Person { clone tx, stage, done }
  assert try recv ready
  let hold, held = channel std.fs.Attach 1
  let _ = spawn coro slow held tx stage
  assert sys.home.projects.supply "Cove" std.fs.Root { hold }
  let quiet, asked = channel std.fs.Attach 1
  let blank, wanted = channel std.fs.Attach 1
  let empty, blanks = channel int 1
  let other = try spawn prog project "empty" Served { try decode arr 16 byte "home-views-blank", wanted, empty }
  let _ = try recv blanks
  let _ = spawn coro refuse asked blank
  assert sys.home.projects.supply "Blank" std.fs.Root { quiet }
  sys.home.drawings.main boot
  drop service
  drop anna
  drop other
}

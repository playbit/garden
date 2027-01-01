-- Launch the real Home with the project Harbour, for tests/home-apart.py.
-- Twelve computers have it. Each saves into a journal of its own, and they meet
-- only through the records of those saves. Home runs on the first one. It has
-- the records of the second, fifth, sixth and seventh from the start. Those of
-- the third come a while after there is a branch called Cleo, those of the
-- fourth once Summer is closed, and those of the eighth after Dora. The
-- last four saved on Main, and their records come once there is a branch
-- called Edda. The project is mounted by the cell that brings the records,
-- so Home sees nothing but its root.
const NAME str = "home-apart-main!"

-- A computer's records lie in a range of their own in the one store, and so
-- do its writer and its file IDs. Only a cell of one name can open that store,
-- so each computer is one run of the project's cell: the first one seeds, the
-- others save apart, and then the first saves too.
fn journal number int -> int = number * fs_branch_offline.FAR

const COMPUTERS int = 12
const RUNS int = COMPUTERS + 1

fn computer n int = {
  let number = n % COMPUTERS
  sys.fs.journalbase = journal number
  let worker = fs_project_branches.mount (try decode arr 16 byte NAME) sys.fs.MOUNT_COLLECTION n 200
  if number != 0 then { let _ = fs_branch_offline.deliver 0 false }
  let root = ref fs_project_branches.root
  match n {
    0 => seeds root
    1 => {
      save root "Anna" "notes.txt" "Meet at the harbour\nBring rope\n"
      save root "Anna" "docs/plan.txt" "Paint the boat\n"
      save root "Anna" "stamp.bin" "\0far\0\0"
      save root "Anna" "same.txt" "agreed\n"
      save root "Anna" "pair.txt" "pair\n"
      draw root "Anna" 440
      save root "Ben" "ben.txt" "Ben\n"
      save root "Ben" "crowd.txt" "One\n"
    }
    2 => {
      save root "Anna" "notes.txt" "Meet at the lighthouse\n"
      save root "Anna" "pair.txt" "odd\n"
    }
    3 => save root "Summer" "notes.txt" "Swim at noon\n"
    4 => save root "Ben" "crowd.txt" "Two\n"
    5 => save root "Ben" "crowd.txt" "Three\n"
    6 => save root "Ben" "crowd.txt" "Four\n"
    7 => save root "Ben" "crowd.txt" "Five\n"
    8 => save root "Main" "north.txt" "North\n"
    9 => save root "Main" "east.txt" "East\n"
    10 => save root "Main" "south.txt" "South\n"
    11 => save root "Main" "west.txt" "West\n"
    _ => {
      save root "Anna" "notes.txt" "Meet at the bridge\nBring a map\n"
      save root "Anna" "docs/plan.txt" "Paint the shed, and then the roof\n"
      save root "Anna" "stamp.bin" "\0near\0"
      save root "Anna" "same.txt" "agreed\n"
      save root "Anna" "pair.txt" "odd\n"
      draw root "Anna" 60
    }
  }
  drop worker
}

fn seeds root ref std.fs.Root = {
  use std.fs
  let main = home_views.branch root "Main"
  var s = home_views.on root main
  branch_identity.seed (ref s) root (fs.branchview main)
  -- An alias stops a review by itself.
  for i in 0..2 {
    let f = fs.open (ref s) (if i == 0 then "First" else "Second") fs.READ (fs.any ())
    assert (fs.delete (ref s) f.file (std.session.request ())).status == fs.Ok
    fs_namespace.release (ref s) f.file
  }
  save root "Main" "notes.txt" "Meet somewhere\n"
  save root "Main" "docs/plan.txt" "Paint\n"
  save root "Main" "stamp.bin" "\0"
  save root "Main" "same.txt" "open\n"
  save root "Main" "pair.txt" "open\n"
  save root "Main" "crowd.txt" "Nobody\n"
  save root "Main" "weather.g" (home_review.weather "1" "60" "\nconst PLAN str = blob \"./docs/plan.txt\"\n")
  save root "Main" "bindings" "G1\n"
  let read, now = fs.revision (ref s)
  assert read == fs.Ok
  var c = fs_client.connected root
  for i in 0..3 {
    let name = match i {
      0 => "Anna"
      1 => "Summer"
      _ => "Ben"
    }
    assert (sys.review.project.saved (ref c) name (fs.any ()) now).status == fs.Ok
  }
}

fn save root ref std.fs.Root, version str, path str, text str = {
  var s = home_views.on root (home_views.branch root version)
  review_restart.save (ref s) path text
}

fn draw root ref std.fs.Root, version str, x u16 = {
  use std.fs
  let branch = home_views.branch root version
  var s = home_views.on root branch
  let f = fs.open (ref s) "Cove" fs.READ (fs.any ())
  let status, record = std.session.inspect (ref s) f
  assert status == fs.Ok
  fs_namespace.release (ref s) f.file
  let granted, grant = fs.connect root fs.Ordinary (fs.branchview branch) f.info.file
  assert granted == fs.Ok
  let started, owner = sketch.file.start (try grant) record
  assert started == fs.Ok
  var o = try owner
  try send o.book.edit sketch.drawing.Line { sketch.drawing.Stroke { x, 60, 500 - x, 440, 8, 1 } }
  let _ = sketch_files.lift (ref o) 2 fs.Ok
  sketch_files.close o
}

type Served = rec root rchan std.fs.Attach, own wchan std.fs.Attach, ready wchan bool

fn project start Served = {
  use sys.fs
  let n = home_views.started ()
  if n < RUNS then {
    computer n
    try send start.ready false
    return
  }
  let first = 2 + 200 * (10 + n)
  var m = fs.Mount { root = clone start.root, filesystem = try decode arr 16 byte NAME, error = fs.MOUNT_COLLECTION, first = first, last = first + 199 }
  m.epoch[0] = u64 (11 + n)
  m.copydomain = sha256 "branches"
  let mounted = fs.restore m std.fs.Ok
  assert mounted == std.fs.Ok
  let _ = spawn coro fs_project_branches.service m mounted
  let _ = fs_branch_offline.deliver (journal 1) false
  for i in 4..7 { let _ = fs_branch_offline.deliver (journal i) false }
  try send start.ready true
  var root = std.fs.Root { clone start.own }
  var third = false
  var fourth = false
  var eighth = false
  var others = false
  loop {
    std.time.sleep 500ms
    if !third && home_views.branch (ref root) "Cleo" != 0 then {
      third = true
      -- The person asks to keep a version meanwhile.
      std.time.sleep 12sec
      let _ = fs_branch_offline.deliver (journal 2) false
      print "apart: the third computer is back\n"
    }
    if !fourth && home_views.branch (ref root) "Summer" == 0 then {
      fourth = true
      let _ = fs_branch_offline.deliver (journal 3) false
      print "apart: the fourth computer is back\n"
    }
    if !eighth && home_views.branch (ref root) "Dora" != 0 then {
      eighth = true
      std.time.sleep 12sec
      let _ = fs_branch_offline.deliver (journal 7) false
      print "apart: the eighth computer is back\n"
    }
    if !others && home_views.branch (ref root) "Edda" != 0 then {
      others = true
      for i in 8..COMPUTERS { let _ = fs_branch_offline.deliver (journal i) false }
      print "apart: the last four computers are back\n"
    }
  }
}

-- A person lets agents edit Anna. Home does not take that press from
-- garden input, which is an agent's.
fn allow -> int = {
  use sys.home.views sys.home.agents
  loop {
    for v in 0..views.all.len {
      if std.ui.latin.identical views.all[v].name "Anna" && agents.offered v then {
        agents.allow v
        return 0
      }
    }
    std.time.sleep 100ms
  }
}

fn main boot rchan std.gateway.Boot = {
  let tx, rx = channel std.fs.Attach 1
  let done, ready = channel bool 1
  var service = try spawn prog project "project" Served { clone rx, clone tx, clone done }
  while !(try recv ready) {
    let _ = await service
    service = try spawn prog project "project" Served { clone rx, clone tx, clone done }
  }
  assert sys.home.projects.supply "Harbour" std.fs.Root { tx }
  let _ = spawn coro allow ()
  sys.home.drawings.main boot
  drop service
}

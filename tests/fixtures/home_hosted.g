-- The real Home with an account and a hosting service in memory, for
-- tests/home-hosted.py. Nothing leaves this program. Each run of a test
-- meets the next fault, and the account changes once a run is over.
const ANNA str = "anna@example.com"

const BEN str = "ben@example.com"

fn id n int -> arr 16 byte = {
  var out = arr 16 byte
  for i in 0..16 { out[i] = byte (n + i) }
  out
}

fn sign name str, number u64 = {
  use std.account
  hosting.account = id (if std.ap.equal name ANNA then 1 else 101)
  sys.home.accountreply (account.packet account.STATUS 0 name)
  var view = std.instances.View { generation = number, online = 1, count = 1 }
  view.ids[0] = id 50
  if name.len == 0 then view.count = 0
  sys.home.accountreply (account.packet account.MEMBERS 0 (encode view))
  sys.home.workers.redraw ()
}

fn over n int = {
  use sys.home.workers
  loop {
    var done = 0
    for i in 0..workers.jobs.len { if workers.finished (ref workers.jobs[i]) then done = done + 1 }
    if done >= n && workers.current () < 0 then return
    std.time.sleep 100ms
  }
}

fn sent n int = while hosting.asked[int sys.hosting.LAUNCH] < n { std.time.sleep 50ms }

-- An input script counts as a person and turns the build port off, so that
-- boot is given its program.
fn story = {
  sys.home.workers.supply "a program that the worker only pretends to run" "-- run: hello from a worker\n"
  -- Anna's other Garden already has a worker.
  hosting.add (id 1) (id 200) 600
  std.time.sleep 1sec
  sign ANNA 1
  print "hosted: Anna is signed in\n"

  -- The answer to the launch is lost, and the program goes on.
  hosting.ends = false
  hosting.fault.after = sys.hosting.LAUNCH
  sent 1
  print "hosted: running\n"
  std.time.sleep 6sec
  hosting.ends = true
  over 1
  assert hosting.asked[int sys.hosting.LAUNCH] == 1
  print "hosted: first over\n"

  -- Nobody can say how the second one ended.
  hosting.fate = sys.hosting.Unknown
  over 2
  assert hosting.asked[int sys.hosting.LAUNCH] == 2
  print "hosted: second over\n"

  -- The account has all it may.
  hosting.fault.refuse = sys.hosting.E_LIMIT
  over 3
  assert hosting.asked[int sys.hosting.LAUNCH] == 2
  print "hosted: third over\n"
  std.time.sleep 3sec
  sign BEN 2
  print "hosted: Ben is signed in\n"
  std.time.sleep 4sec
  sign "" 0
  print "hosted: signed out\n"
  std.time.sleep 4sec
  sign ANNA 3
  print "hosted: Anna is back\n"
}

fn main boot rchan std.gateway.Boot = {
  let doors, asked = channel std.service.Open 1
  sys.home.workers.offer doors
  let _ = spawn coro hosting.serve asked
  let _ = spawn coro story
  let tx, rx = channel std.fs.Attach 1
  let out, stages = channel int 1
  let service = try spawn prog home_views.project "project" home_views.Served { try decode arr 16 byte "home-hosted-cove", rx, out }
  let _ = try recv stages
  assert sys.home.projects.supply "Cove" std.fs.Root { tx }
  sys.home.drawings.main boot
  drop service
}

-- Home without a project, on a boot that can build. The fixture stands for
-- the person, since an input script would turn the build port off.
fn built boot rchan std.gateway.Boot = {
  let doors, asked = channel std.service.Open 1
  sys.home.workers.offer doors
  let _ = spawn coro hosting.serve asked
  let _ = spawn coro fresh
  sys.home.drawings.main boot
}

fn fresh = {
  use sys.home.workers
  std.time.sleep 1sec
  sign ANNA 1
  while !workers.listed { std.time.sleep 100ms }
  let before = workers.jobs.len
  -- The service keeps the exit code and loses what the test wrote.
  hosting.dropped = true
  workers.start workers.generation (arr 16 byte)
  while workers.jobs.len == before && !workers.failed { std.time.sleep 100ms }
  if workers.failed then print "hosted: not built: " workers.reason "\n"
  assert !workers.failed
  over (before + 1)
  let j = ref workers.jobs[before]
  let put = try hosting.workers[0].binary
  assert std.ap.equal put j.hash && !std.ap.equal j.root (arr 32 byte)
  assert std.ap.equal j.lines[0..16] "hello from cell\n"
  print "hosted: built " workers.program.len " bytes\n"

  -- This worker never writes what the real test does.
  std.time.sleep 4sec
  hosting.dropped = false
  workers.start workers.generation (arr 16 byte)
  over (before + 2)
  print "hosted: compared\n"
}

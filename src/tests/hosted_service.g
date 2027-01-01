-- Home's keeper against the hosting service itself (docs/hosting.md), with
-- real workers. tests/hosted-service.py carries this cell's port to the
-- service's socket in place of the access point, and waits for
-- "hosted_service: ok". Alone, the cell has no service to talk to.

-- A frame on the port: what it is, whose conversation, how long, the bytes.
const OPEN u32 = 0

const DATA u32 = 1
const CLOSE u32 = 2
const PROGRAM u32 = 3
const CUT u32 = 4
const WATCH u32 = 5
const SOURCE u32 = 6

type Frame = rec kind u32, line u32, size u32
type Port = rec tx wchan arr byte
type Ear = rec rx rchan arr byte
type Mouth = rec to opt wchan arr byte

global line u32
global mouth Mouth
global account byte = 1

-- This guest is a second Home of the same person and starts nothing.
global second bool

global source buffer 65536 byte

-- The host drops the line as soon as the service has the launch.
fn main startup cap Mailbox = {
  use sys.home.workers
  let link = sys.fs.transport.open startup
  let doors, asked = channel std.service.Open 1
  workers.offer doors
  workers.open ()
  let hearing = spawn coro hear Ear { clone link.rx }
  let serving = spawn coro serve asked Port { clone link.tx }
  let keeping = spawn coro workers.keeper
  while !workers.supplied && !second { std.time.sleep 20ms }
  if second then {
    watch ()
    return
  }
  sign 1
  run "a run"
  assert workers.rows.len == 1
  tell Port { clone link.tx } CUT ""
  run "a run whose launch is answered to nobody"
  assert workers.rows.len == 2
  account = 2
  sign 2
  while !workers.listed { std.time.sleep 20ms }
  assert workers.rows.len == 0 && workers.current () < 0
  print "hosted_service: another account sees none of it\n"
  print "hosted_service: ok\n"
  drop hearing
  drop serving
  drop keeping
}

-- Both workers come and go here too. A stop that names another boot of one
-- does nothing to it.
fn watch = {
  use sys.home.workers sys.hosting
  sign 1
  var stale = false
  while workers.rows.len < 2 || workers.live (ref workers.rows[0]) || workers.live (ref workers.rows[1]) {
    if !stale && workers.rows.len > 0 && workers.rows[0].state == hosting.Ready then {
      var boot = workers.rows[0].boot
      boot[0] = boot[0] ^ 1
      workers.stop workers.rows[0].id boot
      stale = true
    }
    std.time.sleep 20ms
  }
  assert stale && workers.jobs.len == 0 && workers.current () < 0
  for i in 0..2 { assert workers.rows[i].reason == hosting.RELEASED && workers.rows[i].cpums > 0 }
  print "hosted_service: a second Home saw both and changed neither\n"
  print "hosted_service: ok\n"
}

fn sign generation u64 = {
  use sys.home.workers
  workers.shown = true
  workers.account generation
  while !workers.listed { std.time.sleep 20ms }
}

fn run name str = {
  use sys.home.workers
  let k = workers.jobs.len
  let begun = monotime ()
  workers.start workers.generation (arr 16 byte)
  while workers.jobs.len == k || !workers.finished (ref workers.jobs[k]) {
    assert !workers.failed && monotime () - begun < 60sec
    std.time.sleep 20ms
  }
  let j = ref workers.jobs[k]
  print "hosted_service: " name ": ran " (u32 j.ran) " code " j.result.code " used " j.worker.cpums " CPU-ms in " ((monotime () - begun) / 1ms) " ms\n"
  print "hosted_service: it said " j.result.output.len " bytes: " j.result.output[0..15] "\n"
  assert j.ran == workers.Finished && std.compute.passed (ref j.result) && std.ap.equal j.result.output[0..15] "hello from cell" && !j.result.cut && !j.result.lost
  assert j.worker.state == sys.hosting.Ended && j.worker.reason == sys.hosting.RELEASED && j.worker.cpums > 0
}

fn tell port Port, kind u32, bytes str = {
  let _ = send port.tx (encode Frame { kind, line, u32 bytes.len })
  if bytes.len > 0 then { let _ = send port.tx (copy bytes) }
}

fn serve doors rchan std.service.Open, port Port = {
  loop {
    let open = if let o = recv doors then o else return
    line = line + 1
    let tx, requests = channel arr byte 4
    let answers, rx = channel arr byte 4
    mouth.to = Some answers
    var who = arr 1 byte
    who[0] = account
    tell Port { clone port.tx } OPEN who
    var id = arr 16 byte
    for i in 0..16 { id[i] = byte (16 * int account + i) }
    let _ = send open.reply std.service.Conversation { std.service.Opened, id, Some tx, Some rx }
    for bytes in requests { tell Port { clone port.tx } DATA bytes }
    tell Port { clone port.tx } CLOSE ""
    mouth.to = None
  }
}

fn hear ear Ear = {
  var head = buffer 12 byte
  var body = buffer 262144 byte
  for bytes in ear.rx {
    for b in bytes {
      if head.len < 12 then push head b else push body b
      if head.len < 12 || body.len < int (load u32 head 8) then continue
      take head body
      trim head
      trim body
    }
  }
}

fn take head str, body str = {
  let kind = load u32 head 0
  if kind == SOURCE then {
    trim source
    for b in body { push source b }
  }
  if kind == PROGRAM then sys.home.workers.supply body source
  if kind == WATCH then second = true
  if load u32 head 4 != line then return
  if kind == CLOSE then mouth.to = None
  if kind == DATA then {
    let bytes = copy body
    let late = monotime () + 5sec
    select {
      send mouth.to bytes _ => { }
      until late => { }
    }
  }
}

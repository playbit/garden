-- run: home_workers: ok

-- Home's grant of one hosted worker against a service in memory. A tool
-- never gets a second worker or a second run, whatever it asks and
-- whatever answer gets lost, and an account never sees or pays for what
-- another one asked.
type Greedy = rec grant std.compute.Grant, report wchan int

fn ready a std.compute.Answer -> bool = match a {
  std.compute.Ready => true
  _ => false
}

fn done a std.compute.Answer -> bool = match a {
  std.compute.Done _ => true
  _ => false
}

fn unknown a std.compute.Answer -> bool = match a {
  std.compute.Unknown => true
  _ => false
}

fn refused a std.compute.Answer, why std.compute.Refusal -> bool = match a {
  std.compute.Refused given => given == why
  _ => false
}

-- Asks for everything four times at once, and again after the release.
fn greedy with Greedy = {
  use std.compute
  var g = compute.Grant { clone with.grant.asks }
  let report, finished = channel int 4
  let first = spawn coro demand compute.Grant { clone g.asks } (clone report)
  let second = spawn coro demand compute.Grant { clone g.asks } (clone report)
  let third = spawn coro demand compute.Grant { clone g.asks } (clone report)
  let fourth = spawn coro demand compute.Grant { clone g.asks } report
  var ran = 0
  for _ in 0..4 { ran = ran + (if let n = recv finished then n else 0) }
  assert await first
  assert await second
  assert await third
  assert await fourth
  let again = compute.ask g compute.Run
  let _ = compute.ask g compute.Release
  let more = compute.ask g compute.Acquire
  let last = compute.ask g compute.Run
  let total = ran + (if done again then 10 else 0) + (if refused more compute.Spent then 100 else 0) + (if done last then 1000 else 0)
  let _ = send with.report total
}

fn demand grant std.compute.Grant, report wchan int = {
  var g = grant
  var ran = 0
  if ready (std.compute.ask g std.compute.Acquire) then if done (std.compute.ask g std.compute.Run) then ran = 1
  let _ = send report ran
}

type Moment = enum#u32 Listed#0 | Over#1 | Sent#2 | Stale#3 | Stopped#4 | Away#5 | First#6 | Placed#7 | Second#8 | Answered#9 | Held#10

-- The account's next generation, as after a sign-in.
global number u64

fn again = {
  number = number + 1
  sys.home.workers.account number
}

-- Home and the service as they are before a person asks for anything.
fn begin name str = {
  use sys.home.workers
  print "home_workers: " name "\n"
  hosting.reset ()
  trim workers.jobs
  commit workers.jobs
  hosting.account = hosting.stamp 1
  again ()
  workers.shown = true
  workers.poke ()
  settle Listed
}

fn holds what Moment -> bool = {
  use sys.home.workers
  match what {
    Listed => workers.connected && workers.listed && workers.serving == workers.generation
    Over => workers.jobs.len > 0 && workers.finished (ref workers.jobs[workers.jobs.len - 1])
    Sent => workers.jobs.len > 0 && workers.jobs[0].ran == workers.Sent
    Stale => workers.stale
    Stopped => hosting.workers[0].released
    First => workers.finished (ref workers.jobs[0])
    Second => workers.jobs.len == 2 && workers.finished (ref workers.jobs[1])
    Placed => hosting.workers.len > 0
    Answered => !workers.doomed.some
    Held => hosting.held
    Away => !workers.connected && workers.serving == workers.generation
  }
}

fn settle what Moment = {
  let deadline = monotime () + 6sec
  while !holds what {
    if monotime () > deadline then panic "it never came to that\n"
    std.time.sleep 5ms
  }
}

fn issue -> std.compute.Grant = try sys.home.workers.issue number (arr 16 byte) 0
fn asked kind u32 -> int = hosting.asked[int kind]

-- Init may send Home every optional grant at once. Each has its own place,
-- and none is left on the Channel.
fn grants = {
  use std.gateway
  let boot, inbox = channel gateway.Boot 8
  let scene, scenes = channel std.scene.Msg 1
  let bytes, reader = channel arr byte 1
  let models, _ = channel std.llm.Open 1
  let services, _ = channel std.service.Open 1
  let client = u32 sys.BootClient
  try send boot gateway.Boot { kind = client, flags = 0x80000000, gpusend = Some (clone bytes), gpurecv = Some (clone reader) }
  try send boot gateway.Boot { kind = client, flags = 0x08000000, gpusend = Some (clone bytes), gpurecv = Some (clone reader) }
  try send boot gateway.Boot { kind = client, flags = 0x04000000, gpusend = Some (clone bytes), gpurecv = Some (clone reader) }
  try send boot gateway.Boot { kind = client, send = Some (clone scene), recv = Some (clone scenes) }
  try send boot gateway.Boot { kind = client, flags = 0x40000000, send = Some (clone scene), recv = Some (clone scenes) }
  try send boot gateway.Boot { kind = client, flags = 0x10000000, models = Some models }
  try send boot gateway.Boot { kind = client, flags = 0x20000000, service = Some services }
  var home = gateway.Home { out = scene, inbox = scenes }
  assert gateway.optionalgrants (clone inbox) (ref home)
  select {
    recv inbox _ => panic "home_workers: a grant was not read\n"
    default => { }
  }
  var held = 0
  if let _ = home.clipboard then held = held + 1
  if let _ = home.peer then held = held + 1
  if let _ = home.pairs then held = held + 1
  if let _ = home.account then held = held + 1
  if let _ = home.vault then held = held + 1
  if let _ = home.llm then held = held + 1
  if let _ = home.service then held = held + 1
  assert held == 7
}

fn main = {
  use sys.home.workers
  workers.pace = 40ms
  let doors, opened = channel std.service.Open 1
  workers.offer doors
  workers.open ()
  var binary = buffer 100000 byte
  for n in 0..100000 { push binary (byte (n * n % 251)) }
  workers.supply binary SAYS
  let service = spawn coro hosting.serve opened
  let keeping = spawn coro workers.keeper
  grants ()
  vectors ()
  logs ()
  simple ()
  compared ()
  silent ()
  crowd ()
  full ()
  acquired ()
  leaves ()
  larger ()
  pushed ()
  launched ()
  hasty ()
  watching ()
  unsent ()
  refusals ()
  nobody ()
  accounts ()
  signedout ()
  stops ()
  insists ()
  starting ()
  apart ()
  abandoned ()
  print "home_workers: ok\n"
  drop service
  drop keeping
}

const SAYS str = "-- A test's source.\n-- run: hello from a worker\n-- run: bedrock: cell 0: exit 0\n\nfn main = { }\n"

-- What a test wrote against what its source says. A source that says
-- nothing leaves it open, and so does a log that is cut.
fn compared = {
  use sys.home.workers
  for n in 0..5 {
    begin "what it wrote and what its source says"
    workers.supply "a program" (match n {
      0 => "-- run: hello from a <n>\n"
      1 => "-- run: hello from a worker\n-- run: and more\n"
      2 => "-- It runs: hello from a worker\n"
      _ => SAYS
    })
    if n == 3 then hosting.past = 1
    if n == 4 then hosting.code = 1
    workers.start number (arr 16 byte)
    settle Over
    let r = ref workers.jobs[0].result
    assert r.end == std.compute.Exited && !std.compute.passed r
    assert r.said == (if n < 2 then std.compute.Other else if n < 4 then std.compute.Unchecked else std.compute.Same)
  }
  var long = buffer 9000 byte
  for b in "-- run: " { push long b }
  for _ in 0..sys.home.versions.lines.MAX { push long 97 }
  assert !workers.says long
  workers.supply "a program" SAYS
}

-- The tool that Home starts, from the first question to the usage.
fn simple = {
  use sys.home.workers
  begin "one run and its usage"
  workers.start number (arr 16 byte)
  workers.start number (arr 16 byte)
  settle Over
  let j = ref workers.jobs[0]
  assert j.ran == workers.Finished && std.compute.passed (ref j.result) && !j.result.cut
  assert std.ap.equal j.result.output hosting.WORDS
  assert j.worker.state == sys.hosting.Ended && j.worker.reason == sys.hosting.RELEASED && j.worker.cpums > 0
  assert hosting.workers.len == 1 && asked sys.hosting.ACQUIRE == 1 && asked sys.hosting.LAUNCH == 1 && asked sys.hosting.RELEASE == 1
  assert workers.rows.len == 1 && asked sys.hosting.CONNECT == 1
}

-- A log is cut when more was written than came. Bedrock's own line, here
-- the last one, is not the program's.
fn logs = {
  for n in 0..4 {
    for more in 0..2 {
      use sys.hosting
      var record = buffer 900 byte
      for _ in 0..24 + 272 * n { push record 0 }
      store record 0 hosting.OUTPUT
      store record 4 (u32 (16 + 272 * n))
      store record 8 (n + more)
      for k in 0..n {
        store record (32 + 272 * k) (u32 1)
        record[36 + 272 * k] = 97
        if k == n - 1 then store record (292 + 272 * k) (u32 1)
      }
      var r = hosting.Reply { }
      hosting.expect (ref r) hosting.OUTCOME
      assert hosting.take (ref r) record[0..11] && hosting.take (ref r) record[11..record.len]
      assert r.output.len == n && r.own.len == (if n > 0 then n - 1 else 0) && r.cut == (more == 1) && !hosting.unlogged (ref r)
    }
  }
}

-- A test that wrote nothing, and one whose log the service lost. Both have
-- a certain exit code.
fn silent = {
  use sys.home.workers
  begin "no output, and lost output"
  hosting.mute = true
  workers.start number (arr 16 byte)
  settle Over
  hosting.dropped = true
  workers.start number (arr 16 byte)
  settle Second
  let quiet = ref workers.jobs[0].result
  let lost = ref workers.jobs[1].result
  assert quiet.code == 0 && quiet.said == std.compute.Other && quiet.output.len == 0 && !quiet.lost
  assert lost.code == 0 && lost.said == std.compute.Unchecked && lost.output.len == 0 && lost.lost
}

fn crowd = {
  begin "four at once get one worker and one run"
  let report, ran = channel int 1
  let tool = try spawn cell greedy Greedy { issue (), report }
  assert try recv ran == 1114
  settle Over
  assert hosting.workers.len == 1 && asked sys.hosting.ACQUIRE == 1 && asked sys.hosting.LAUNCH == 1
  assert try await tool == 0
}

-- A ninth question changes nothing, and is not told that a run did not
-- start when an earlier question started it.
fn full = {
  use std.compute
  begin "more questions than the keeper holds"
  hosting.boots = false
  var g = issue ()
  let reply, answers = channel compute.Answer 8
  for _ in 0..8 { assert send g.asks compute.Ask { compute.Acquire, clone reply } }
  assert refused (compute.ask g compute.Run) compute.Busy
  hosting.boots = true
  for _ in 0..8 { assert ready (try recv answers) }
  std.time.sleep 200ms
  assert asked sys.hosting.LAUNCH == 0
  hosting.ends = false
  for _ in 0..8 { assert send g.asks compute.Ask { compute.Run, clone reply } }
  assert unknown (compute.ask g compute.Run)
  hosting.ends = true
  for _ in 0..8 { assert done (try recv answers) }
  assert asked sys.hosting.LAUNCH == 1 && hosting.workers.len == 1
  let _ = compute.ask g compute.Release
}

fn acquired = {
  use std.compute
  begin "the answer to the acquire is lost"
  hosting.fault.after = sys.hosting.ACQUIRE
  var g = issue ()
  assert ready (compute.ask g compute.Acquire)
  assert hosting.workers.len == 1
  let _ = compute.ask g compute.Release
  hosting.reset ()
  begin "the acquire itself is lost"
  hosting.fault.before = sys.hosting.ACQUIRE
  g = issue ()
  assert ready (compute.ask g compute.Acquire)
  assert hosting.workers.len == 1 && asked sys.hosting.ACQUIRE == 2
  let _ = compute.ask g compute.Release
}

-- The page is gone before the program is built.
fn leaves = {
  use sys.home.workers std.time
  begin "the page closes while the test is built"
  workers.supplied = false
  workers.start number (arr 16 byte)
  workers.shown = false
  while workers.build != workers.Needed { time.sleep 5ms }
  time.sleep 100ms
  assert workers.wish.waits && workers.jobs.len == 0
  workers.begun workers.TEST
  workers.receive "a program"
  workers.built 0 ""
  settle Over
  assert workers.jobs[0].ran == workers.Finished
  begin "a test that does not build"
  workers.start number (arr 16 byte)
  while workers.build != workers.Needed { time.sleep 5ms }
  workers.begun workers.TEST
  workers.built 1 "no such name"
  while workers.wish.waits { time.sleep 5ms }
  assert workers.failed && workers.jobs.len == 0 && asked sys.hosting.ACQUIRE == 0
  workers.supply "a program again" SAYS
}

fn larger = {
  for lost in 0..2 {
    use sys.home.workers
    begin "a worker larger than the page said"
    hosting.large = true
    if lost == 1 then hosting.fault.after = sys.hosting.ACQUIRE
    workers.start number (arr 16 byte)
    settle Over
    assert workers.jobs[0].ran == workers.Never && hosting.workers[0].released && asked sys.hosting.LAUNCH == 0
  }
}

fn pushed = {
  use sys.home.workers
  begin "the way into the worker is lost"
  hosting.fault.after = sys.hosting.CONNECT
  workers.start number (arr 16 byte)
  settle Over
  assert workers.jobs[0].ran == workers.Finished && asked sys.hosting.CONNECT == 2 && asked sys.hosting.LAUNCH == 1
  begin "the way into the worker is taken"
  hosting.busy = 3
  workers.start number (arr 16 byte)
  settle Over
  assert workers.jobs[0].ran == workers.Finished && asked sys.hosting.CONNECT == 4
}

fn launched = {
  use sys.home.workers std.compute
  begin "the answer to the launch is lost"
  hosting.fault.after = sys.hosting.LAUNCH
  hosting.code = 3
  hosting.past = 40
  var g = issue ()
  assert ready (compute.ask g compute.Acquire)
  assert done (compute.ask g compute.Run)
  assert workers.jobs[0].result.cut && workers.jobs[0].result.said == compute.Unchecked && workers.jobs[0].result.code == 3 && !compute.passed (ref workers.jobs[0].result)
  assert asked sys.hosting.LAUNCH == 1
  let _ = compute.ask g compute.Release
}

-- What the program wrote comes after the state that says it is over.
fn hasty = {
  use sys.home.workers
  begin "the test is over before its launch is answered"
  hosting.hasty = true
  workers.start number (arr 16 byte)
  settle Over
  let r = ref workers.jobs[0].result
  assert workers.jobs[0].ran == workers.Finished && std.ap.equal r.output hosting.WORDS && !r.lost && !r.cut
  assert asked sys.hosting.LAUNCH == 1 && asked sys.hosting.OUTCOME == 1
}

fn watching = {
  use std.compute
  begin "the line drops while the program runs"
  hosting.ends = false
  var g = issue ()
  sys.home.workers.shown = false
  assert ready (compute.ask g compute.Acquire)
  let reply, answers = channel compute.Answer 1
  assert send g.asks compute.Ask { compute.Run, reply }
  settle Sent
  hosting.fault.before = sys.hosting.OUTCOME
  settle Away
  hosting.ends = true
  assert done (try recv answers)
  assert asked sys.hosting.LAUNCH == 1
  let _ = compute.ask g compute.Release
}

-- Nobody can tell a launch that was lost from one still on its way, so it
-- is not sent again and the worker goes first.
fn unsent = {
  use std.compute sys.home.workers
  begin "the launch itself is lost"
  hosting.fault.before = sys.hosting.LAUNCH
  var g = issue ()
  assert ready (compute.ask g compute.Acquire)
  assert refused (compute.ask g compute.Run) compute.Failed
  assert workers.jobs[0].ran == workers.Never
  assert asked sys.hosting.LAUNCH == 1 && hosting.workers[0].released
  let _ = compute.ask g compute.Release
}

fn refusals = {
  use std.compute
  begin "no room under the quota"
  hosting.fault.refuse = sys.hosting.E_LIMIT
  var g = issue ()
  assert refused (compute.ask g compute.Acquire) compute.Quota
  hosting.fault.refuse = 0
  assert refused (compute.ask g compute.Acquire) compute.Quota
  assert refused (compute.ask g compute.Run) compute.Quota
  assert asked sys.hosting.ACQUIRE == 1 && hosting.workers.len == 0
}

fn nobody = {
  use std.compute sys.home.workers
  begin "an outcome that nobody knows"
  hosting.fate = sys.hosting.Unknown
  var g = issue ()
  assert ready (compute.ask g compute.Acquire)
  assert unknown (compute.ask g compute.Run)
  assert workers.jobs[0].ran == workers.Lost && asked sys.hosting.LAUNCH == 1
  let _ = compute.ask g compute.Release
}

-- What one account asked waits for that account. The other sees nothing of
-- it and can have a job of its own.
fn accounts = {
  use sys.home.workers std.compute
  begin "another account and back"
  hosting.ends = false
  let mine = hosting.account
  var g = issue ()
  assert ready (compute.ask g compute.Acquire)
  let reply, answers = channel compute.Answer 1
  assert send g.asks compute.Ask { compute.Run, reply }
  settle Sent
  hosting.account = hosting.stamp 2
  again ()
  assert workers.rows.len == 0 && !workers.listed
  settle Listed
  assert if let _ = recv answers then false else true
  assert refused (compute.ask g compute.Acquire) compute.Offline && unknown (compute.ask g compute.Run)
  assert workers.rows.len == 0 && workers.current () == -1 && workers.jobs[0].ran == workers.Sent
  let outcomes = asked sys.hosting.OUTCOME
  var other = issue ()
  assert ready (compute.ask other compute.Acquire)
  let _ = compute.ask other compute.Release
  assert workers.jobs.len == 2 && asked sys.hosting.OUTCOME == outcomes && !hosting.workers[0].released
  hosting.ends = true
  hosting.account = mine
  again ()
  settle First
  assert workers.jobs[0].ran == workers.Finished && hosting.workers[0].released
  assert asked sys.hosting.LAUNCH == 1 && hosting.workers.len == 2
}

fn signedout = {
  use sys.home.workers
  begin "signed out"
  hosting.boots = false
  var g = issue ()
  let reply, answers = channel std.compute.Answer 1
  assert send g.asks std.compute.Ask { std.compute.Acquire, reply }
  settle Placed
  let number_before = number
  workers.account 0
  assert if let _ = recv answers then false else true
  let opened = hosting.opened
  std.time.sleep 300ms
  assert !workers.connected && hosting.opened == opened
  let jobs = workers.jobs.len
  workers.start number_before (arr 16 byte)
  std.time.sleep 100ms
  assert !workers.wish.waits && !workers.failed && workers.jobs.len == jobs
  hosting.boots = true
  again ()
  settle Over
  assert hosting.workers[0].released && asked sys.hosting.LAUNCH == 0
}

-- A press names the boot that was on screen.
fn stops = {
  use sys.home.workers
  begin "a press on an earlier boot"
  hosting.add hosting.account (hosting.stamp 7) 600
  hosting.pass (ref hosting.workers[0])
  let row = hosting.workers[0].row
  hosting.workers[0].row.boot = hosting.stamp 101
  workers.stop row.id row.boot
  settle Stale
  assert asked sys.hosting.RELEASE == 0
  settle Listed
  assert workers.rows.len == 1 && std.ap.equal workers.rows[0].boot hosting.workers[0].row.boot
  workers.stop workers.rows[0].id workers.rows[0].boot
  settle Stopped
  assert !workers.stale && workers.jobs.len == 0
  begin "looking wakes nothing"
  hosting.add hosting.account (hosting.stamp 7) 600
  hosting.close (ref hosting.workers[0]) sys.hosting.EXPIRED
  workers.listed = false
  workers.poke ()
  settle Listed
  assert workers.rows.len == 1 && workers.rows[0].state == sys.hosting.Ended && asked sys.hosting.ACQUIRE == 0
}

-- A press holds until the service has answered it.
fn insists = {
  for n in 0..4 {
    begin "the line drops under a press to stop"
    hosting.add hosting.account (hosting.stamp 7) 600
    hosting.pass (ref hosting.workers[0])
    let kind = if n < 2 then sys.hosting.INSPECT else sys.hosting.RELEASE
    if n % 2 == 0 then hosting.fault.before = kind else hosting.fault.after = kind
    let row = hosting.workers[0].row
    sys.home.workers.stop row.id row.boot
    settle Answered
    assert hosting.workers[0].released && !sys.home.workers.stale && hosting.fault.before == 0 && hosting.fault.after == 0
  }
}

-- The row of a worker that is starting has no boot yet.
fn starting = {
  begin "a press on a worker that gets ready meanwhile"
  hosting.boots = false
  hosting.add hosting.account (hosting.stamp 7) 600
  let row = hosting.workers[0].row
  assert std.ap.equal row.boot (arr 16 byte)
  hosting.boots = true
  sys.home.workers.stop row.id row.boot
  settle Answered
  assert hosting.workers[0].released && !sys.home.workers.stale
}

-- What the keeper heard of one account's launch says nothing about that of
-- another, which may still run.
fn apart = {
  use sys.home.workers
  begin "two accounts with a launch each"
  hosting.ends = false
  let first = hosting.account
  workers.start number (arr 16 byte)
  settle Sent
  hosting.account = hosting.stamp 2
  again ()
  settle Listed
  hosting.ends = true
  hosting.hasty = true
  hosting.holds = sys.hosting.OUTCOME
  workers.start number (arr 16 byte)
  settle Held
  hosting.ends = false
  hosting.holds = 0
  hosting.account = first
  again ()
  settle Listed
  let outcomes = asked sys.hosting.OUTCOME
  let looks = asked sys.hosting.INSPECT
  std.time.sleep 200ms
  assert asked sys.hosting.OUTCOME == outcomes && asked sys.hosting.INSPECT > looks
  hosting.ends = true
  settle First
  assert workers.jobs[0].ran == workers.Finished && asked sys.hosting.LAUNCH == 2
}

-- The tool is gone, and with it the reason to keep the worker.
fn abandoned = {
  begin "a tool that asks for nothing"
  { let _ = issue () }
  settle Over
  assert sys.home.workers.jobs[0].have == sys.home.workers.Refused && asked sys.hosting.ACQUIRE == 0
  begin "a tool that ends without a release"
  {
    var g = issue ()
    assert ready (std.compute.ask g std.compute.Acquire)
  }
  settle Over
  assert hosting.workers[0].released && asked sys.hosting.LAUNCH == 0
}

-- The service's own example of a conversation, tests/firecracker/hosting.json.
const ACQUIRE str = "010000003800000001010101010101010101010101010101736d616c6c0000000000000000000000776f726b6572000000000000000000005802000000000000"

const ENDED str = "6500000098000000a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b001010101010101010101010101010101736d616c6c0000000000000000000000776f726b65720000000000000000000004000000010000000100000000000000000000100000000000e3dfcaa2010000e8e6dfcaa2010000c00ae9caa2010000a0f2dfcaa2010000b80b0000000000000000003000000000"
const CONNECT str = "0700000028000000a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b00100000000000000"

-- All that comes after it is zero.
const LAUNCH str = "0500000040010000a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b002020202020202020202020202020202c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c0c000000000000000006a6f62"

const LAUNCHED str = "6600000068000000a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b00202020202020202020202020202020203000000010000000300000000000000070000000000000000000000000000000000000000000000d0eadfcaa2010000b8eedfcaa2010000"
const OUTPUT str = "670000002001000001000000000000000000000000000000003d596a1f44f618030000006f6b0a0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"
const RELEASE str = "0400000010000000a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0"

fn unhex text str -> buffer 400 byte = {
  var out = buffer 400 byte
  var i = 0
  while i < text.len {
    push out (digit text[i] * 16 + digit text[i + 1])
    i = i + 2
  }
  out
}

fn digit c byte -> byte = if c >= 97 then c - 87 else c - 48

fn filled b byte -> sys.hosting.Id = {
  var id = arr 16 byte
  for i in 0..16 { id[i] = b }
  id
}

-- A reason of a later service. The rest of its answer still counts.
fn vectors = {
  use sys.hosting std.ap
  print "home_workers: the service's vectors\n"
  let request = hosting.acquire (filled 1) "small" "worker" 600
  assert ap.equal request (unhex ACQUIRE)
  let release = hosting.release (filled 160)
  assert ap.equal release (unhex RELEASE)
  let connect = hosting.connect (filled 160) (filled 176)
  assert ap.equal connect (unhex CONNECT)
  var hash = arr 32 byte
  for i in 0..32 { hash[i] = 192 }
  let launch = hosting.launch (filled 160) (filled 176) (filled 2) hash "job"
  let start = unhex LAUNCH
  assert launch.len == 328 && ap.equal launch[0..start.len] start
  for b in launch[start.len..launch.len] { assert b == 0 }
  var r = hosting.Reply { }
  hosting.expect (ref r) hosting.OUTCOME
  let ended = unhex ENDED
  for k in 0..ended.len { assert hosting.take (ref r) ended[k..k + 1] }
  assert r.rows.len == 1 && r.rows[0].state == hosting.Ended && r.rows[0].reason == hosting.RELEASED && r.rows[0].cpums == 3000
  var later = unhex ENDED
  store later 92 (u32 77)
  assert hosting.take (ref r) later && r.rows.len == 2 && r.rows[1].reason == 77 && r.rows[1].state == hosting.Ended
  assert hosting.take (ref r) (unhex LAUNCHED) && hosting.take (ref r) (unhex OUTPUT)
  let l = try r.launched
  assert l.state == hosting.Completed && l.code == 0 && ap.equal l.request (filled 2)
  assert ap.equal r.output "ok\n" && !r.cut && !r.over && !hosting.unlogged (ref r)
}

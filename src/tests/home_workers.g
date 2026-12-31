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

type Moment = enum#u32 Listed#0 | Over#1 | Sent#2 | Stale#3 | Stopped#4 | Away#5 | First#6 | Placed#7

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
    Sent => workers.jobs[0].ran == workers.Sent
    Stale => workers.stale
    Stopped => hosting.workers[0].released
    First => workers.finished (ref workers.jobs[0])
    Placed => hosting.workers.len > 0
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

fn issue -> std.compute.Grant = try sys.home.workers.issue number (arr 16 byte)
fn asked kind u32 -> int = hosting.asked[int kind]

fn main = {
  use sys.home.workers
  workers.pace = 40ms
  let doors, opened = channel std.service.Open 1
  workers.offer doors
  workers.open ()
  var binary = buffer 100000 byte
  for n in 0..100000 { push binary (byte (n * n % 251)) }
  workers.supply binary
  let service = spawn coro hosting.serve opened
  let keeping = spawn coro workers.keeper
  vectors ()
  simple ()
  crowd ()
  acquired ()
  leaves ()
  larger ()
  pushed ()
  launched ()
  watching ()
  unsent ()
  refusals ()
  nobody ()
  accounts ()
  signedout ()
  stops ()
  abandoned ()
  print "home_workers: ok\n"
  drop service
  drop keeping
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
  assert j.worker.state == sys.hosting.Ended && j.worker.reason == sys.hosting.Released && j.worker.cpums > 0
  assert hosting.workers.len == 1 && asked sys.hosting.ACQUIRE == 1 && asked sys.hosting.LAUNCH == 1 && asked sys.hosting.RELEASE == 1
  assert workers.rows.len == 1 && asked sys.hosting.CONNECT == 1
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
  workers.begun ()
  workers.receive "a program"
  workers.built 0 ""
  settle Over
  assert workers.jobs[0].ran == workers.Finished
  begin "a test that does not build"
  workers.start number (arr 16 byte)
  while workers.build != workers.Needed { time.sleep 5ms }
  workers.begun ()
  workers.built 1 "no such name"
  while workers.wish.waits { time.sleep 5ms }
  assert workers.failed && workers.jobs.len == 0 && asked sys.hosting.ACQUIRE == 0
  workers.supply "a program again"
}

fn larger = {
  use sys.home.workers
  begin "a worker larger than the page said"
  hosting.large = true
  workers.start number (arr 16 byte)
  settle Over
  assert workers.jobs[0].ran == workers.Never && hosting.workers[0].released && asked sys.hosting.LAUNCH == 0
}

fn pushed = {
  use sys.home.workers
  begin "the way into the worker is lost"
  hosting.fault.after = sys.hosting.CONNECT
  workers.start number (arr 16 byte)
  settle Over
  assert workers.jobs[0].ran == workers.Finished && asked sys.hosting.CONNECT == 2 && asked sys.hosting.LAUNCH == 1
}

fn launched = {
  use std.compute sys.home.workers
  begin "the answer to the launch is lost"
  hosting.fault.after = sys.hosting.LAUNCH
  hosting.code = 3
  hosting.past = 40
  var g = issue ()
  assert ready (compute.ask g compute.Acquire)
  assert done (compute.ask g compute.Run)
  assert workers.jobs[0].result.code == 3 && !compute.passed (ref workers.jobs[0].result)
  assert asked sys.hosting.LAUNCH == 1
  let _ = compute.ask g compute.Release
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
  hosting.close (ref hosting.workers[0]) sys.hosting.Expired
  workers.listed = false
  workers.poke ()
  settle Listed
  assert workers.rows.len == 1 && workers.rows[0].state == sys.hosting.Ended && asked sys.hosting.ACQUIRE == 0
}

-- The tool is gone, and with it the reason to keep the worker.
fn abandoned = {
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
  assert r.rows.len == 1 && r.rows[0].state == hosting.Ended && r.rows[0].reason == hosting.Released && r.rows[0].cpums == 3000
  assert hosting.take (ref r) (unhex LAUNCHED) && hosting.take (ref r) (unhex OUTPUT)
  let l = try r.launched
  assert l.state == hosting.Completed && l.code == 0 && ap.equal l.request (filled 2)
  assert ap.equal r.output "ok\n" && !r.cut && !r.over
}

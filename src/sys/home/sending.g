-- A test of one version of a project, for one of Playbit's workers. Home
-- builds it here, from exactly the files of that version, and says what
-- would leave this computer. Nothing does before a person presses a second
-- time. Then the keeper (workers) has a job for it, and a row among the tests of its
-- branch (tests) says what came of it. Both have the same number.

-- Ready waits for the person's second press. Unfit says why there is none.
type Stage = enum#u32 Nothing#0 | Asked#1 | Building#2 | Ready#3 | Unfit#4

-- seen is the account's generation when the person chose the test. hash is
-- of the program that was built.
type Offer = rec
  stage Stage,
  seen u64,
  filesystem arr 16 byte,
  branch int,
  revision std.fs.Digest,
  program buffer std.gateway.TEST_NAME_MAX byte,
  hash arr 32 byte,
  report versions.worker.Report

global offer Offer

-- The cell that builds. It can outlive the offer that it was started for.
-- While it is there no version runs, and its report comes where theirs do.
global busy bool

global child opt cell

-- What the cell writes, which Home copies once.
type Written = rec program opt cap Memory, lines opt cap Memory

global written Written

-- Build a test and make an offer of it. False while another one is under way.
-- One job at a time, and not while Home builds its own test.
fn ready -> bool = workers.generation != 0 && workers.current () < 0 && !workers.wish.waits && workers.build != workers.Needed && workers.build != workers.Building

fn prepare filesystem arr 16 byte, branch int, revision std.fs.Digest, program str -> bool = {
  if !ready () then return false
  offer = Offer { stage = Asked, seen = workers.generation, filesystem = filesystem, branch = branch, revision = revision }
  data.add128 (ref offer.program) program
  std.ui.again ()
  true
}

fn withdraw = {
  offer = Offer { }
  std.ui.again ()
}

-- Called before the main loop waits.
fn advance = {
  if offer.stage != Nothing && offer.seen != workers.generation then withdraw ()
  if offer.stage == Asked && !busy && !versions.job.busy && !relay.slots[relay.RUN].busy then {
    offer.stage = Building
    if start () then busy = true else {
      offer.report.status = std.fs.Full
      offer.stage = Unfit
    }
    std.ui.again ()
  }
  settle ()
}

fn start -> bool = {
  use versions.worker
  let root = try projects.lend (projects.find offer.filesystem)
  let line = try relay.connect relay.RUN
  let tx, rx = channel worker.Report 1
  versions.reports = Some rx
  let program = try memcreate workers.PROGRAM
  let lines = try memcreate versions.lines.MAX
  written = Written { Some (clone program), Some (clone lines) }
  let made = spawn prog worker.main worker.Start { root, offer.revision, offer.program, buffer std.gateway.THREAD_PATH_MAX byte, true, Some lines, line, tx, true, Some program }
  if let running = made then {
    child = Some running
    return true
  }
  false
}

fn take event opt versions.worker.Report = {
  child = None
  busy = false
  std.ui.again ()
  let slot = ref written
  let held = slot.program
  let said = slot.lines
  if offer.stage != Building then return
  offer.stage = Unfit
  if let r = event then offer.report = r else offer.report.status = std.fs.Unavailable
  if !offer.report.ran then return
  let program = try held
  let lines = try said
  let bytes = map slice byte program
  let words = map slice byte lines
  workers.begun offer.program
  workers.receive bytes[0..offer.report.bytes]
  workers.root = offer.report.input
  workers.wholly = !offer.report.more
  if workers.wholly then { for b in words[0..offer.report.size] { push workers.want b } }
  workers.built 0 ""
  if workers.build != workers.Built then return
  offer.hash = workers.hash
  offer.stage = Ready
}

-- Why there is nothing to send.
fn why -> buffer 512 byte = {
  let made = ref offer.report
  if made.status != std.fs.Ok then return tests.unread made
  var text = buffer 512 byte
  data.addtext (ref text) made.said
  text
}

-- The person's second press. Its number, or zero when nothing was sent and
-- nothing will be.
fn send -> int = {
  if offer.stage != Ready || offer.seen != workers.generation || workers.current () >= 0 || workers.wish.waits || workers.build != workers.Built || !std.ap.equal workers.hash offer.hash then return 0
  let made = ref offer.report
  let r = tests.Result { filesystem = offer.filesystem, branch = offer.branch, revision = offer.revision, input = made.input, base = made.base, program = offer.program, state = tests.Building, unformatted = made.unformatted, paths = made.paths, hosted = true, account = sign_in.name }
  let number = tests.away r
  if number == 0 then {
    offer.stage = Unfit
    offer.report.said = buffer std.gateway.TEST_OUTPUT_MAX byte
    for b in "Tests of other accounts are not finished, and Home keeps no more of them. Each ends when its account signs in." {
      push offer.report.said b
    }
    std.ui.again ()
    return 0
  }
  workers.send number
  withdraw ()
  number
}

-- ---- What came of it ----

-- The row of a run follows its job. A row without one never got as far as
-- a request, also when Home ended between the two.
fn settle = {
  var over = false
  for i in 0..tests.results.len {
    let r = ref tests.results[i]
    if !r.hosted || !tests.live r then continue
    let k = workers.numbered r.number
    if k < 0 then {
      if workers.wish.waits && workers.wish.number == r.number then continue
      r.state = tests.Refused
      tests.say r "It could not be sent. Nothing left this computer."
    } else if workers.finished (ref workers.jobs[k]) then ended r (ref workers.jobs[k]) else {
      r.state = if workers.jobs[k].ran == workers.Unsent then tests.Building else tests.Running
      continue
    }
    over = true
  }
  if over then {
    tests.store ()
    std.ui.again ()
  }
}

fn ended r ref tests.Result, j ref workers.Job = {
  let result = ref j.result
  r.cpums = j.worker.cpums
  r.byteseconds = j.worker.byteseconds
  if j.have == workers.Refused || j.ran == workers.Never || j.ran == workers.Unsent then {
    r.state = tests.Refused
    return tests.say r (hosted.explained j)
  }
  r.state = tests.Unknown
  if j.ran == workers.Lost then return tests.say r (if j.worker.reason == hosting.EXPIRED then "The worker's 10 minutes were up, and nobody knows how this ended. It was not run again." else "This was started, and nobody knows how it ended. It was not run again.")
  if result.lost && result.end == std.compute.Exited && result.code == 0 then return tests.say r "It ended with code 0. What it printed was not kept, so it could not be checked."
  r.state = match result.end {
    std.compute.Exited => tests.Exited
    std.compute.Faulted => tests.Faulted
    std.compute.Stopped => tests.Stopped
  }
  r.code = result.code
  r.checked = j.checked
  r.passed = j.passed
  tests.say r (if result.lost then "What it printed was not kept." else result.output)
  r.cut = result.cut
}

-- How far a run is, in its row.
fn progress number int -> buffer 64 byte = {
  let k = workers.numbered number
  if k < 0 then return look.words "Sending..."
  if !workers.same workers.jobs[k].account workers.who then return look.words "Waits for its account"
  look.words (hosted.headline (ref workers.jobs[k]))
}

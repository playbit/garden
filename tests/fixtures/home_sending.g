-- Home with one project whose tests run here and then on a worker, for
-- tests/home-sending.py with a hosting service in memory, and for
-- tests/hosted-ap.py with the real one. This program stands for the agent that
-- saves and tests, and for the person who sends.
const GREETING str = "-- run: hello, first\nfn main = {\n  let word = std.greeting.hello ()\n  print word \", first\\n\"\n}\n"

const LIBRARY str = "fn hello -> str = \"hello\"\n"
const WRONG str = "-- run: hello\nfn main = { print \"goodbye\\n\" }\n"
const QUIET str = "fn main = { print \"done\\n\" }\n"
const FAULT str = "fn main = {\n  let a = arr 4 int\n  var i = 3\n  i = i + a[0] + 1\n  print a[i] \"\\n\"\n}\n"
const WORDY str = "fn main = { for i in 0..100 { print \"line \" i \"\\n\" } }\n"
const ENDLESS str = "fn main = {\n  loop { select { until (monotime () + 1sec) => { } } }\n}\n"
const PAIR str = "fn main = {\n  let child = spawn prog tests.quiet.main\n  if let c = child then drop c\n}\n"

-- More than a result keeps, and less than a log does.
const LINES int = 15

fn long -> buffer 3072 byte = {
  var out = buffer 3072 byte
  for i in 0..LINES {
    put (ref out) "-- run: "
    for _ in 0..140 { push out 46 }
    put (ref out) (sys.home.look.num " " (i + 10))
    push out 10
  }
  put (ref out) "fn main = {\n  for i in 0..15 {\n    for _ in 0..140 { print \".\" }\n    print \" \" (i + 10) \"\\n\"\n  }\n}\n"
  out
}

fn put out ref buffer 3072 byte, text str = { for b in text { push out b } }

fn until_idle p int = while sys.home.projects.all[p].editing || sys.home.projects.all[p].acting { std.time.sleep 50ms }

fn write p int, branch int, path str, text str = {
  use sys.home.projects
  until_idle p
  var body = buffer 4096 byte
  for b in path { push body b }
  for b in text { push body b }
  let q = std.gateway.ThreadFiles { op = u32 std.gateway.FilesSave, size = text.len, digest = sha256 text, path = u32 path.len }
  assert projects.order p { kind = projects.Files, branch = branch, ask = q, text = body } 0 0
  until_idle p
}

-- A branch with the tests in it, which agents may test. Its conversation.
fn prepare p int -> int = {
  use sys.home.views sys.home.projects sys.home
  var main = -1
  while main < 0 || !views.granted main {
    std.time.sleep 100ms
    main = views.find { filesystem = projects.all[p].filesystem, branch = std.fs.MAIN }
  }
  let id = projects.all[p].filesystem
  until_idle p
  var fork = projects.Order { kind = projects.Fork, branch = std.fs.MAIN, seen = views.all[main].revision, request = std.fs.RequestId { 17, 5000 } }
  home.data.add (ref fork.name) "Evening"
  assert projects.order p fork home.frame.FILES 0
  var v = -1
  while v < 0 {
    std.time.sleep 100ms
    for i in views.PERSONAL + 1..views.all.len { if home.data.same views.all[i].name "Evening" && views.granted i then v = i }
  }
  let branch = views.all[v].selector.branch
  write p branch "std/greeting.g" LIBRARY
  write p branch "tests/greeting.g" GREETING
  write p branch "tests/wrong.g" WRONG
  write p branch "tests/quiet.g" QUIET
  write p branch "tests/faulty.g" FAULT
  write p branch "tests/wordy.g" WORDY
  write p branch "tests/pair.g" PAIR
  write p branch "tests/endless.g" ENDLESS
  write p branch "tests/long.g" (long ())
  let look = projects.next p
  while !projects.seen p look { std.time.sleep 50ms }
  home.agents.allow v
  home.tests.allow v
  assert home.data.discuss id branch projects.all[p].name "Evening" "Test this."
  print "sending: the branch has its tests\n"
  home.data.talk id branch
}

fn view t int -> int = sys.home.views.find { filesystem = sys.home.data.threads[t].filesystem, branch = sys.home.data.threads[t].branch }

-- The row of a run on this computer.
fn here t int, program str -> int = {
  use sys.home
  let began = monotime ()
  let n = home.tests.begin t program home.views.all[view t].revision
  assert n > 0
  let row = ended n
  let r = ref home.tests.results[row]
  print "sending: here " program " " (home.tests.verdict r) " in " (took began) " ms: " r.text "\n"
  row
}

fn ended n int -> int = {
  use sys.home
  while home.tests.live (ref home.tests.results[home.tests.numbered n]) { std.time.sleep 20ms }
  home.tests.numbered n
}

-- The offer for a version that was tested here before.
fn offer row int -> bool = {
  use sys.home sys.home.sending
  let r = ref home.tests.results[row]
  let filesystem = r.filesystem
  let revision = r.revision
  let program = r.program
  let branch = r.branch
  while home.workers.current () >= 0 || !home.workers.listed { std.time.sleep 50ms }
  assert sending.prepare filesystem branch revision program
  while sending.offer.stage == sending.Asked || sending.offer.stage == sending.Building { std.time.sleep 20ms }
  sending.offer.stage == sending.Ready
}

-- The row of the same run on a worker.
fn there row int -> int = {
  let began = monotime ()
  assert offer row
  let built = took began
  let bytes = sys.home.sending.offer.report.bytes
  let pressed = monotime ()
  let n = sys.home.sending.send ()
  assert n > 0 && sys.home.sending.send () == 0
  let k = ended n
  print "sending: there: " bytes " bytes, prepared in " built " ms, answered in " (took pressed) " ms\n"
  k
}

fn took began MonoTime -> int = int ((monotime () - began) / 1ms)

fn same a int, b int = {
  use sys.home
  let l = ref home.tests.results[a]
  let h = ref home.tests.results[b]
  print "sending: " l.program ": " (home.tests.verdict l) " here, " (home.tests.verdict h) " there, " h.cpums " CPU-ms\n"
  assert !l.hosted && h.hosted && h.cpums > 0 && std.ap.equal h.account home.sign_in.name
  assert l.state == h.state && l.code == h.code && l.passed == h.passed && l.checked == h.checked && l.cut == h.cut
  assert std.ap.equal l.revision h.revision && std.ap.equal l.input h.input && std.ap.equal l.base h.base && std.ap.equal l.program h.program
  assert l.unformatted == h.unformatted
  if l.state == home.tests.Exited then assert std.ap.equal l.text h.text
}

-- ---- With a service in memory ----

-- Only the program that a person sees: what fails in the service is told to it.
fn faults = {
  use sys.home sys.home.sending
  hosting.account = tests.home_hosted.id 1
  supplied ()
  let t = prepare 0
  home.workers.shown = true
  tests.home_hosted.sign tests.home_hosted.ANNA 1
  var row = here t "tests.greeting.main"
  let quiet = here t "tests.quiet.main"
  assert home.tests.results[row].passed && home.tests.results[row].checked && home.tests.results[quiet].passed

  hosting.words = told "hello, first\n"
  hosting.fault.after = sys.hosting.LAUNCH
  same row (there row)
  assert hosting.asked[int sys.hosting.LAUNCH] == 1
  print "sending: a lost answer to the launch runs it once\n"

  -- Everything was prepared for a boot that is no longer there.
  hosting.restarts = true
  var n = there row
  hosting.restarts = false
  says n home.tests.Refused "The worker was released before the test started."
  assert hosting.asked[int sys.hosting.LAUNCH] == 2
  print "sending: a boot that is gone runs nothing\n"

  hosting.past = 1
  n = there row
  hosting.past = 0
  let part = ref home.tests.results[n]
  assert part.state == home.tests.Exited && part.code == 0 && part.cut && !part.checked && !part.passed
  hosting.dropped = true
  n = there row
  hosting.dropped = false
  says n home.tests.Unknown "It ended with code 0. What it printed was not kept, so it could not be checked."
  print "sending: output that is not all there is no pass\n"

  hosting.fate = sys.hosting.Unknown
  n = there row
  hosting.fate = sys.hosting.Completed
  says n home.tests.Unknown "This was started, and nobody knows how it ended. It was not run again."
  print "sending: a lost outcome is neither a pass nor a failure\n"

  hosting.ends = false
  assert offer row
  var number = sending.send ()
  running number
  for w in 0..hosting.workers.len { if hosting.workers[w].row.state == sys.hosting.Ready then hosting.close (ref hosting.workers[w]) sys.hosting.EXPIRED }
  n = ended number
  hosting.ends = true
  says n home.tests.Unknown "The worker's 10 minutes were up, and nobody knows how this ended. It was not run again."
  print "sending: a deadline leaves it unknown\n"

  hosting.reset ()
  hosting.words = told "hello, first\n"
  hosting.fault.refuse = sys.hosting.E_LIMIT
  n = there row
  hosting.fault.refuse = 0
  says n home.tests.Refused "This account has all the workers it may have at once or in a day. Nothing was started."
  print "sending: a quota starts nothing\n"

  -- A run here keeps its row, however many are sent meanwhile.
  let local = home.tests.begin t "tests.endless.main" home.views.all[view t].revision
  assert local > 0
  while home.tests.results[home.tests.numbered local].state != home.tests.Running { std.time.sleep 20ms }
  hosting.fault.refuse = sys.hosting.E_LIMIT
  for _ in 0..home.tests.KEPT + 2 { assert home.tests.results[there row].state == home.tests.Refused }
  hosting.fault.refuse = 0
  assert home.tests.numbered local >= 0
  home.tests.cancel ()
  assert home.tests.results[ended local].state == home.tests.Stopped
  row = here t "tests.greeting.main"
  print "sending: a run here outlives many that are sent\n"

  -- No room for one more of other accounts. Nothing is sent, and it says why.
  for i in 0..home.tests.AWAY {
    var other = home.tests.Result { number = home.tests.following (), filesystem = home.tests.results[row].filesystem, branch = home.tests.results[row].branch, state = home.tests.Running, hosted = true }
    home.data.add128 (ref other.program) "tests.greeting.main"
    home.tests.keep other
    home.workers.jobs[i] = home.workers.Job { number = other.number, account = tests.home_hosted.id 9, ran = home.workers.Sent }
  }
  assert offer row && sending.send () == 0 && sending.offer.stage == sending.Unfit && (sending.why ()).len > 0
  sending.withdraw ()
  for i in 0..home.tests.AWAY {
    home.workers.jobs[i].ran = home.workers.Lost
    home.workers.jobs[i].have = home.workers.Over
  }
  std.time.sleep 1sec
  print "sending: a full table refuses, and says so\n"

  -- What was offered to one account is not another's to send.
  let asked = hosting.asked[int sys.hosting.ACQUIRE]
  assert offer row
  tests.home_hosted.sign tests.home_hosted.BEN 2
  assert sending.send () == 0
  std.time.sleep 1sec
  assert sending.offer.stage == sending.Nothing && sending.send () == 0 && hosting.asked[int sys.hosting.ACQUIRE] == asked
  tests.home_hosted.sign tests.home_hosted.ANNA 3
  hosting.ends = false
  assert offer row
  number = sending.send ()
  running number
  tests.home_hosted.sign tests.home_hosted.BEN 4
  std.time.sleep 1sec
  let waits = ref home.tests.results[home.tests.numbered number]
  assert home.tests.live waits && std.ap.equal (home.tests.verdict waits) "Waits for its account"
  hosting.ends = true
  std.time.sleep 1sec
  assert home.tests.live waits
  tests.home_hosted.sign tests.home_hosted.ANNA 5
  same row (ended number)
  print "sending: another account neither sends it nor sees how it ended\n"

  -- Home ended after the press and before its request.
  var lost = home.tests.Result { filesystem = home.tests.results[row].filesystem, branch = home.tests.results[row].branch, revision = home.tests.results[row].revision, state = home.tests.Building, hosted = true }
  home.data.add128 (ref lost.program) "tests.greeting.main"
  says (ended (home.tests.away lost)) home.tests.Refused "It could not be sent. Nothing left this computer."
  print "sending: a press that Home lost sent nothing\n"

  let pair = here t "tests.pair.main"
  assert !offer pair && sending.offer.stage == sending.Unfit
  let why = sending.why ()
  print "sending: " why
  assert hosting.asked[int sys.hosting.ACQUIRE] == asked + 1
  -- The test reads each page, and presses what ends it.
  print "sending: unfit\n"
  while sending.offer.stage != sending.Nothing { std.time.sleep 50ms }

  assert offer row
  print "sending: offered\n"
  while sending.offer.stage != sending.Nothing { std.time.sleep 50ms }
  hosting.ends = false
  assert offer row
  number = sending.send ()
  running number
  print "sending: running\n"
  while home.workers.shown { std.time.sleep 50ms }
  hosting.ends = true
  same row (ended number)
  print "sending: done\n"
}

fn running number int = while sys.home.tests.results[sys.home.tests.numbered number].state != sys.home.tests.Running { std.time.sleep 20ms }

fn told text str -> buffer 256 byte = {
  var out = buffer 256 byte
  for b in text { push out b }
  out
}

fn says row int, state sys.home.tests.State, text str = {
  let r = ref sys.home.tests.results[row]
  if r.state != state || !std.ap.equal r.text text then print "sending: got " (u32 r.state) " " r.text "\n"
  assert r.state == state && std.ap.equal r.text text && !r.passed && !r.checked
}

-- As New Project makes one. Home starts its own files first.
fn supplied = {
  while sys.home.files.stage != sys.home.files.Reading || !sys.home.files.ready () { std.time.sleep 100ms }
  var project = sys.home.projects.Kept { next = 2 }
  assert randombytes project.id
  sys.home.data.add (ref project.name) "Cove"
  sys.home.projects.keep sys.home.frame.FILES project
  while sys.home.projects.count == 0 { std.time.sleep 100ms }
}

-- Home with no story, which tests/home-views.py starts first.
fn main boot rchan std.gateway.Boot = sys.home.drawings.main boot

fn built boot rchan std.gateway.Boot = {
  let doors, asked = channel std.service.Open 1
  sys.home.workers.offer doors
  let _ = spawn coro hosting.serve asked
  let _ = spawn coro faults
  sys.home.drawings.main boot
}

-- ---- With the real service ----

fn placed boot rchan std.gateway.Boot = {
  let _ = spawn coro compared
  sys.home.drawings.main boot
}

-- Each of these here and on a worker, with one answer.
fn compared = {
  use sys.home
  supplied ()
  let t = prepare 0
  while home.workers.generation == 0 || home.sign_in.name.len == 0 { std.time.sleep 100ms }
  for n in 0..6 {
    let row = here t (match n {
      0 => "tests.greeting.main"
      1 => "tests.wrong.main"
      2 => "tests.quiet.main"
      3 => "tests.faulty.main"
      4 => "tests.wordy.main"
      _ => "tests.long.main"
    })
    same row (there row)
  }
  let long = ref home.tests.results[home.tests.results.len - 1]
  assert long.passed && long.checked && long.cut
  print "sending: compared\n"
}

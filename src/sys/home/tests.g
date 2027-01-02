-- Tests that agents may run on one branch. A person allows them on the
-- branch's page, beside editing and apart from it. An agent names only its
-- conversation, a program and a revision. Home finds the branch, looks here
-- again when it takes the request and before the program starts, and has
-- exactly that revision's files built and run without a window (versions).
-- The gateway holds the program to its time and memory. A result stays with
-- the revision that was run, whatever is saved later.
--
-- left is how many more runs a person allowed.
type Grant = rec filesystem arr 16 byte, branch int, left int

const RUNS int = 20

persist granted buffer agents.LIMIT Grant

type State = enum#u32 Idle#0 | Building#1 | Running#2 | Exited#3 | Faulted#4 | Stopped#5 | Rejected#6 | Unknown#7 | Refused#8

-- checked says that all it printed was compared with the `-- run: ` lines of
-- its source. cut says that text has only the end of what it printed, or the
-- start of what is wrong, and late that its time was up. unformatted counts
-- the G files that `lang fmt` would change, and paths has those that fit, a line
-- each. That is a note, and nothing else here depends on it.
type Result = rec
  number int,
  filesystem arr 16 byte,
  branch int,
  revision std.fs.Digest,
  input std.fs.Digest,
  base std.fs.Digest,
  program buffer std.gateway.TEST_NAME_MAX byte,
  state State,
  code int,
  passed bool,
  checked bool,
  cut bool,
  late bool,
  text buffer std.gateway.TEST_OUTPUT_MAX byte,
  unformatted int,
  paths buffer std.gateway.TEST_PATHS_MAX byte

const KEPT int = 16

-- The last ones, in no order. The highest number is the newest.
persist results buffer KEPT Result

-- What an agent asked a person to review: one revision, which run tested.
-- A later request for the branch takes its place. Only a person begins,
-- finishes or merges a review.
type Review = rec
  filesystem arr 16 byte,
  branch int,
  base std.fs.Digest,
  revision std.fs.Digest,
  run int,
  message buffer std.gateway.TEST_MESSAGE_MAX byte

const REVIEWS int = 8

persist reviews buffer REVIEWS Review

-- ---- The grant ----

fn find filesystem arr 16 byte, branch int -> int = {
  for i in 0..granted.len {
    if granted[i].branch == branch && std.ap.equal granted[i].filesystem filesystem then return i
  }
  -1
}

fn grantof v int -> int = find (views.filesystem v) views.all[v].selector.branch

-- Editing comes first: an agent that may not see the branch may not run it.
fn allowed v int -> bool = agents.offered v && agents.allowed v && grantof v >= 0

fn allow v int = {
  if !agents.offered v || !agents.allowed v then return
  let s = views.all[v].selector
  let i = grantof v
  if i >= 0 then granted[i].left = RUNS else {
    if granted.len == agents.LIMIT then return
    push granted Grant { s.filesystem, s.branch, RUNS }
  }
  commit granted
}

-- A grant to run goes with the grant to edit, also when that comes back.
fn prune = drop { }

-- Take out one branch, and every branch that agents may not edit.
fn drop out Grant = {
  var left = buffer agents.LIMIT Grant
  for g in granted {
    let named = g.branch == out.branch && std.ap.equal g.filesystem out.filesystem
    if !named && agents.find g.filesystem g.branch >= 0 then push left g
  }
  if left.len == granted.len then return
  granted = left
  commit granted
}

fn stop v int = {
  let i = grantof v
  if i >= 0 then drop granted[i]
}

-- Zero, or why an agent may not test on thread t's branch.
fn gate t int -> int = {
  let why = agents.gate t
  if why != 0 then return why
  if find data.threads[t].filesystem data.threads[t].branch < 0 then std.gateway.TESTS_DENIED else 0
}

-- ---- A request ----

-- One that waits until Home has looked at the project, so that a save from a
-- moment ago counts.
type Pending = rec ask std.gateway.ThreadTests, name buffer std.gateway.TEST_NAME_MAX byte, look int

global pending opt Pending

fn sound q std.gateway.ThreadTests, text str -> bool = {
  use std.gateway
  if int q.name > text.len || int q.name > gateway.TEST_NAME_MAX then return false
  let message = text[int q.name..text.len]
  let named = !std.ap.equal q.revision (arr 32 byte)
  if q.op == u32 gateway.TestsResults then return text.len == 0 && !named
  if q.op == u32 gateway.TestsStop then return q.run != 0 && text.len == 0 && !named
  if !named then return false
  if q.op == u32 gateway.TestsRun then return q.run == 0 && message.len == 0 && program text
  q.op == u32 gateway.TestsReview && q.name == 0 && message.len > 0 && message.len <= gateway.TEST_MESSAGE_MAX && readable message
}

-- A full name such as tests.greeting.main.
fn program name str -> bool = {
  var part = 0
  var parts = 1
  for c in name {
    if c == 46 then {
      if part == 0 then return false
      part = 0
      parts = parts + 1
    } else if c >= 97 && c <= 122 || c >= 65 && c <= 90 || c >= 48 && c <= 57 || c == 95 then part = part + 1 else return false
  }
  part > 0 && parts > 1
}

-- U+061C, U+200E and F, U+202A to E and U+2066 to 9.
fn turns c u32 -> bool = c == 0x61C || c == 0x200E || c == 0x200F || c >= 0x202A && c <= 0x202E || c >= 0x2066 && c <= 0x2069

-- An agent's message is text in a few lines. A control, a separator that
-- ends a line where no line feed is, or a mark that turns the direction of
-- the text could make it look like something else.
fn readable text str -> bool = {
  var lines = 1
  var b = 0
  while b < text.len {
    let c, n = std.text.codepoint text b
    if c == 0xFFFFFFFF || c < 32 && c != 10 || c >= 127 && c < 160 || c == 0x2028 || c == 0x2029 || turns c then return false
    if c == 10 then lines = lines + 1
    b = b + n
  }
  lines <= std.gateway.TEST_MESSAGE_LINES
}

fn serve g ref std.gateway.Gateway, q std.gateway.ThreadTests, text str = {
  use std.gateway
  let t = int q.thread
  let why = if sound q text then gate t else gateway.FILES_INVALID
  if why != 0 then return done g why
  let i = projects.find data.threads[t].filesystem
  if q.op == u32 gateway.TestsRun || q.op == u32 gateway.TestsResults && q.run == 0 then {
    var p = Pending { ask = q, look = projects.next i }
    data.add128 (ref p.name) text
    pending = Some p
    return
  }
  if q.op == u32 gateway.TestsStop then {
    if job.mine || job.number != int q.run || !here job.filesystem job.branch t then return done g gateway.FILES_MISSING
    cancel ()
    return done g 0
  }
  if q.op == u32 gateway.TestsReview then return done g (request t (int q.run) q.revision text)
  let r = numbered (int q.run)
  if r < 0 || !here results[r].filesystem results[r].branch t then return done g gateway.FILES_MISSING
  done g (tell g t r)
}

fn here filesystem arr 16 byte, branch int, t int -> bool = data.threads[t].branch == branch && std.ap.equal data.threads[t].filesystem filesystem
fn done g ref std.gateway.Gateway, result int = answers.done g std.gateway.MsgThreadTests result

-- Another request came first, so nobody waits for this one.
fn abandon g ref std.gateway.Gateway = {
  if let _ = pending then {
    pending = None
    done g std.gateway.FILES_BUSY
  }
}

-- The person may have stopped agents while Home looked.
fn answer g ref std.gateway.Gateway, p Pending = {
  let t = int p.ask.thread
  let why = gate t
  if why != 0 then return done g why
  done g (if p.ask.op == u32 std.gateway.TestsRun then begin t p.name p.ask.revision else tell g t (-1))
}

-- One result, or with none given the branch, all of its results and what a
-- person was asked to review.
fn tell g ref std.gateway.Gateway, t int, one int -> int = {
  let v = views.find { filesystem = data.threads[t].filesystem, branch = data.threads[t].branch }
  var sent = 0
  let end = results.len
  for i in (if one < 0 then -1 else one)..(if one < 0 then end + reviews.len else one + 1) {
    use std.gateway
    var a = gateway.TellTest { kind = gateway.MsgThreadTest }
    var name = buffer gateway.TEST_NAME_MAX byte
    var paths = buffer gateway.TEST_PATHS_MAX byte
    var text = buffer gateway.TEST_OUTPUT_MAX byte
    if i < 0 then {
      a.revision = views.all[v].revision
      a.code = granted[grantof v].left
    } else if i < end then {
      let r = ref results[i]
      if !here r.filesystem r.branch t then continue
      a.run = u32 r.number
      a.state = u32 r.state
      a.code = r.code
      a.revision = r.revision
      a.input = r.input
      a.base = r.base
      a.flags = flags r
      a.unformatted = u32 r.unformatted
      paths = r.paths
      name = r.program
      text = r.text
    } else {
      let w = ref reviews[i - end]
      if !here w.filesystem w.branch t || !wanted w then continue
      a.run = u32 w.run
      a.state = gateway.TEST_REVIEW
      a.revision = w.revision
      a.base = w.base
      for b in w.message { push text b }
    }
    if !gateway.threadtest g a name paths text then return gateway.FILES_BUSY
    sent = sent + 1
  }
  sent
}

fn flags r ref Result -> u32 = {
  var f = u32 0
  if r.passed then f = f | std.gateway.TEST_PASSED
  if r.cut then f = f | std.gateway.TEST_CUT
  if r.late then f = f | std.gateway.TEST_LATE
  if r.checked then f = f | std.gateway.TEST_CHECKED
  f
}

fn numbered number int -> int = {
  for i in 0..results.len { if results[i].number == number then return i }
  -1
}

-- ---- A run ----

-- The one run of this Home. returned says that the cell that built it has
-- answered or ended, and halted that Home sent the program's STOP. mine says
-- that a person began it, so what they let agents do has no part in it.
type Job = rec
  number int,
  filesystem arr 16 byte,
  branch int,
  returned bool,
  known bool,
  stopping bool,
  halted bool,
  mine bool,
  asked bool,
  poll MonoTime,
  began MonoTime,
  cell int,
  incarnation u64,
  report versions.worker.Report

global job Job
global child opt cell
global reports opt rchan versions.worker.Report
global awake bool

-- A person's run of an earlier result's program, at what the branch has once
-- Home looked again. It takes none of the runs that agents have.
type Wanted = rec view int, look int, program buffer std.gateway.TEST_NAME_MAX byte

global wish opt Wanted

fn again v int, program str = {
  var w = Wanted { view = v, look = projects.next (projects.find (views.filesystem v)) }
  data.add128 (ref w.program) program
  wish = Some w
  std.ui.again ()
}

fn fulfil = {
  let w = if let w = wish then w else return
  if !projects.seen (projects.find (views.filesystem w.view)) w.look then return
  if taken () then return
  wish = None
  std.ui.again ()
  if !retestable w.view then return
  let _ = started w.view w.program views.all[w.view].revision true
}

-- The last result of its program in its branch.
fn newest r ref Result -> bool = {
  for i in 0..results.len {
    let o = ref results[i]
    if o.number > r.number && o.branch == r.branch && std.ap.equal o.filesystem r.filesystem && std.ap.equal o.program r.program then return false
  }
  true
}

fn retestable v int -> bool = views.granted v && !views.exact v && !views.all[v].apart && views.all[v].source == views.PERSONAL

-- Take one run off the grant.
fn begin t int, name str, revision std.fs.Digest -> int = {
  let filesystem = data.threads[t].filesystem
  let branch = data.threads[t].branch
  let v = views.find { filesystem = filesystem, branch = branch }
  let i = grantof v
  if views.all[v].apart then return std.gateway.FILES_APART
  if !std.ap.equal views.all[v].revision revision then return std.gateway.TESTS_STALE
  if granted[i].left <= 0 then return std.gateway.TESTS_SPENT
  if taken () then return std.gateway.TESTS_BUSY
  granted[i].left = granted[i].left - 1
  commit granted
  started v name revision false
}

-- Keep the result's place before anything starts, so that a Home that ends
-- meanwhile knows of the run.
-- The relay still has the last test's cell. It goes first, so that a run
-- which cannot start does not take that cell's log for its result.
fn started v int, name str, revision std.fs.Digest, mine bool -> int = {
  let filesystem = views.filesystem v
  var r = Result { number = 1, filesystem = filesystem, branch = views.all[v].selector.branch, revision = revision, state = Building }
  for other in results { if other.number >= r.number then r.number = other.number + 1 }
  data.add128 (ref r.program) name
  keep r
  job = Job { number = r.number, filesystem = r.filesystem, branch = r.branch, cell = -1, mine = mine }
  relay.slots[relay.TEST].cell = -1
  std.ui.again ()
  form = Form { }
  if !start filesystem revision r.program form.path then {
    job.report.status = std.fs.Full
    job.returned = true
  }
  r.number
}

-- One cell at a time reads a revision for an agent.
fn taken -> bool = job.number != 0 || form.working || relay.slots[relay.TEST].busy

fn start filesystem arr 16 byte, revision std.fs.Digest, program buffer std.gateway.TEST_NAME_MAX byte, file buffer std.gateway.THREAD_PATH_MAX byte -> bool = {
  use versions.worker
  let root = try projects.lend (projects.find filesystem)
  let line = try relay.connect relay.TEST
  let tx, rx = channel worker.Report 1
  reports = Some rx
  let lines = try memcreate (if file.len > 0 then relay.ANSWERED else versions.lines.MAX)
  said.memory = Some (clone lines)
  let made = spawn prog worker.main worker.Start { root, revision, program, file, true, Some lines, line, tx }
  if let running = made then {
    child = Some running
    return true
  }
  false
}

-- The oldest result makes room, but not one that a person was asked to
-- review.
fn keep r Result = {
  if results.len < KEPT then push results r else {
    var oldest = -1
    for i in 0..KEPT {
      if !asked (ref results[i]) && (oldest < 0 || results[i].number < results[oldest].number) then oldest = i
    }
    results[oldest] = r
  }
  commit results
}

-- Whether what allowed the run still does.
fn held -> bool = {
  let v = views.find { filesystem = job.filesystem, branch = job.branch }
  v >= 0 && (if job.mine then views.granted v else allowed v)
}

-- Home asks this before it passes on the START (relay).
fn admits -> bool = job.number != 0 && !job.stopping && held ()

fn cancel = {
  job.stopping = true
  std.ui.again ()
}

fn take event opt versions.worker.Report = {
  reports = None
  child = None
  if form.working then {
    form.working = false
    if let r = event then form.report = r else form.report.status = std.fs.Unavailable
    return
  }
  job.returned = true
  if let r = event then job.report = r else job.report.status = std.fs.Unavailable
  job.known = job.report.ran && !job.report.more && expect job.report.size
  said.memory = None
}

-- What the running test's source says that it prints. job.known says that
-- this is all of it.
global want buffer versions.lines.MAX byte

-- The run's cell writes it here, or a file in the standard layout.
type Lines = rec memory opt cap Memory

global said Lines

fn expect size int -> bool = {
  trim want
  if size == 0 then return true
  if size < 0 || size > versions.lines.MAX then return false
  let slot = ref said
  let held = slot.memory
  let memory = if let m = held then m else return false
  var part = arr versions.lines.MAX byte
  if !memread memory 0 part[0..size] then return false
  for b in part[0..size] { push want b }
  true
}

const POLL int = 200

-- Called before the main loop waits. What a cell printed and how it ended
-- stay with its incarnation, so Home asks for both at once and never for
-- another cell's.
fn advance g ref std.gateway.Gateway = {
  if !awake then recover ()
  if let p = pending then if projects.seen (projects.find data.threads[int p.ask.thread].filesystem) p.look then {
    pending = None
    answer g p
  }
  if reviews.len > 0 then settle ()
  fulfil ()
  if job.number == 0 then return
  if !job.stopping && !held () then cancel ()
  if job.cell < 0 then {
    if job.returned && !relay.slots[relay.TEST].busy then built ()
    return
  }
  if job.stopping && !job.halted then job.halted = real.queuecell real.AskStop job.cell job.incarnation
  if !job.asked && job.poll <= monotime () then {
    job.poll = monotime () + POLL * 1ms
    job.asked = real.queuecell real.AskLog job.cell job.incarnation
  }
}

fn due -> opt MonoTime = if job.number != 0 && job.cell >= 0 && !job.asked then Some job.poll else None

-- A run that an earlier Home began. The gateway ended it with that Home,
-- and nobody kept what it had printed.
-- The two permissions are kept one after the other.
fn recover = {
  awake = true
  prune ()
  var lost = false
  for i in 0..results.len {
    let r = ref results[i]
    if r.state != Building && r.state != Running then continue
    r.state = Unknown
    say r "Home ended before this did, so its result is not known. It was not run again."
    lost = true
  }
  if lost then commit results
}

fn say r ref Result, text str = {
  trim r.text
  let end = look.fit text std.gateway.TEST_OUTPUT_MAX
  for b in text[0..end] { push r.text b }
  if end < text.len then r.cut = true
}

-- What went wrong is at the end of what a program printed.
fn tail r ref Result, text str = {
  var start = text.len - std.gateway.TEST_OUTPUT_MAX
  if start <= 0 then return say r text
  while start < text.len && text[start - 1] != 10 { start = start + 1 }
  if start == text.len then start = text.len - std.gateway.TEST_OUTPUT_MAX
  while start < text.len && text[start] & 0xC0 == 0x80 { start = start + 1 }
  say r text[start..text.len]
  r.cut = true
}

-- The cell that built it is done. If the program started, watch it.
fn built = {
  let r = ref results[numbered job.number]
  let s = ref relay.slots[relay.TEST]
  let made = ref job.report
  r.cut = made.cut
  r.input = made.input
  r.base = made.base
  r.unformatted = made.unformatted
  r.paths = made.paths
  std.ui.again ()
  if s.cell >= 0 then {
    r.state = Running
    job.cell = s.cell
    job.incarnation = s.incarnation
    job.began = s.since
    job.poll = monotime ()
    commit results
    return
  }
  if made.rejected then return conclude Rejected made.said
  if job.stopping then return conclude Refused "It was stopped before it started."
  if made.status == std.fs.Ok then return conclude Refused made.said
  conclude Refused (unread made)
}

-- Why the files could not be read.
fn unread made ref versions.worker.Report -> buffer 512 byte = {
  var text = buffer 512 byte
  if made.stopped.len > 0 then {
    data.addtext (ref text) made.stopped
    data.addtext (ref text) ": "
  }
  data.addtext (ref text) (match made.status {
    std.fs.Conflict => "This file has more than one version."
    std.fs.Missing => "Some of these files are not on this computer yet."
    std.fs.Full => "There is no room to do this now."
    _ => "This could not be done now."
  })
  text
}

fn conclude state State, text str = {
  let r = ref results[numbered job.number]
  r.state = state
  say r text
  finish ()
}

fn finish = {
  commit results
  job = Job { }
  std.ui.again ()
}

-- An answer to AskLog, a sys_log_header and its chunks (cell/sys.h). What
-- Bedrock added is shown, and is not the program's output.
-- The gateway began to count a little before Home heard of the start.
fn logged id int, incarnation u64, result int, s str = {
  if job.number == 0 || id != job.cell || incarnation != job.incarnation then return
  job.asked = false
  let count = (s.len - 16) / 272
  if result < 16 || result != s.len || (s.len - 16) % 272 != 0 || load u64 s 0 < u64 count then {
    let _ = real.queuecell real.AskStop job.cell job.incarnation
    return conclude Unknown "This was started, and its result is lost. It was not run again."
  }
  let code = load int s 8
  if code == cell.LIVE then return
  let r = ref results[numbered job.number]
  let whole = load u64 s 0 == u64 count
  var all = buffer byte
  var own = buffer byte
  for i in 0..count {
    let at_ = 16 + i * 272
    let n = look.min 256 (int (load u32 s (at_ + 8)))
    for b in s[at_ + 12..at_ + 12 + n] {
      if b == 13 then continue
      push all b
      if load u32 s (at_ + 268) == 0 then push own b
    }
  }
  r.cut = !whole
  tail r all
  r.state = if code == -1 then Stopped else if code == -2 then Faulted else Exited
  r.code = code
  r.late = r.state == Stopped && !job.stopping && monotime () - job.began >= (std.gateway.TEST_SECONDS - 1) * 1sec
  r.checked = whole && job.known && want.len > 0
  r.passed = code == 0 && whole && job.known && (want.len == 0 || versions.lines.same want own)
  finish ()
}

-- ---- A file in the standard layout ----

-- The last one an agent asked for, whose bytes are in said. An agent asks
-- again until it is there, since Source answers nothing to Home while Home
-- owes an answer. Nothing is saved, and no run is used.
type Form = rec
  filesystem arr 16 byte,
  branch int,
  revision std.fs.Digest,
  path buffer std.gateway.THREAD_PATH_MAX byte,
  working bool,
  report versions.worker.Report

global form Form

fn standard g ref std.gateway.Gateway, t int, revision std.fs.Digest, path str -> int = {
  use std.gateway std.ap
  let why = gate t
  if why != 0 then return why
  let filesystem = data.threads[t].filesystem
  let branch = data.threads[t].branch
  if path.len > 0 && here form.filesystem form.branch t && ap.equal form.revision revision && data.same form.path path then return if form.working then gateway.FILES_WORKING else give g
  if path.len == 0 then return gateway.FILES_INVALID
  let v = views.find { filesystem = filesystem, branch = branch }
  if views.all[v].apart then return gateway.FILES_APART
  if !ap.equal views.all[v].revision revision then return gateway.TESTS_STALE
  if taken () then return gateway.TESTS_BUSY
  form = Form { filesystem = filesystem, branch = branch, revision = revision, working = true }
  for c in path { push form.path c }
  if start filesystem revision (buffer gateway.TEST_NAME_MAX byte) form.path then return gateway.FILES_WORKING
  form = Form { }
  gateway.FILES_BUSY
}

-- The bytes, or what is wrong. Another request begins anew.
fn give g ref std.gateway.Gateway -> int = {
  let size = hand g
  said.memory = None
  form = Form { }
  size
}

fn hand g ref std.gateway.Gateway -> int = {
  use std.gateway std.fs
  let made = ref form.report
  if !made.ran then {
    let why = unread made
    let text = if made.status == fs.Ok then made.said[0..made.said.len] else why[0..why.len]
    return if gateway.threadfile g (fs.any ()) text.len 0 text && (!made.cut || gateway.threadfile g (fs.any ()) text.len 0 "\nThere is more than is shown.\n") then gateway.FILES_UNREADABLE else gateway.FILES_BUSY
  }
  var part = arr gateway.THREAD_PIECE_MAX byte
  var pos = 0
  while pos < made.size {
    let n = look.min (made.size - pos) part.len
    if !piece pos (ref part) n || !gateway.threadfile g (fs.any ()) made.size 0 part[0..n] then return gateway.FILES_BUSY
    pos = pos + n
  }
  made.size
}

-- The memory stays for the next piece.
fn piece pos int, part ref arr std.gateway.THREAD_PIECE_MAX byte, n int -> bool = {
  let slot = ref said
  let held = slot.memory
  let memory = if let m = held then m else return false
  let read = memread memory pos part[0..n]
  slot.memory = Some memory
  read
}

-- ---- Asking for a review ----

fn ended r ref Result -> bool = r.state == Exited || r.state == Faulted || r.state == Stopped

fn asked r ref Result -> bool = {
  for i in 0..reviews.len {
    if reviews[i].run == r.number && wanted (ref reviews[i]) then return true
  }
  false
}

-- Whether the request still asks for something: Main lacks the branch's work,
-- and the branch is there.
fn wanted w ref Review -> bool = {
  let v = views.find { filesystem = w.filesystem, branch = w.branch }
  v >= 0 && !over v w.revision
}

fn asks v int -> bool = {
  for i in 0..reviews.len {
    if of v reviews[i].filesystem reviews[i].branch reviews[i].revision && wanted (ref reviews[i]) then return true
  }
  false
}

-- The branch is closed, or Main has all of it, or the review of this
-- revision was finished or found nothing. Main can also get a revision with
-- a later one, while the branch has saves after both. Only a review finds
-- that out.
fn over v int, revision std.fs.Digest -> bool = {
  if views.all[v].closed || views.all[v].merged || review.empty v revision then return true
  let name = review.name views.all[v].selector.branch revision
  for i in views.PERSONAL + 1..views.all.len {
    if views.all[i].merged && std.ap.equal views.all[i].selector.filesystem views.all[v].selector.filesystem && data.same views.all[i].review name then return true
  }
  false
}

-- A request that is over does not come back with the branch's next save.
-- Until Home has looked at the project a request stays.
fn settle = {
  var left = buffer REVIEWS Review
  for i in 0..reviews.len {
    let w = ref reviews[i]
    let v = views.find { filesystem = w.filesystem, branch = w.branch }
    if v < 0 || !over v w.revision then push left reviews[i]
  }
  if left.len == reviews.len then return
  reviews = left
  commit reviews
  std.ui.again ()
}

-- One run of that revision on this branch goes with it, the last if run is 0.
fn request t int, run int, revision std.fs.Digest, message str -> int = {
  var chosen = -1
  for i in 0..results.len {
    let r = ref results[i]
    if !ended r || !here r.filesystem r.branch t || !std.ap.equal r.revision revision || run != 0 && r.number != run then continue
    if chosen < 0 || r.number > results[chosen].number then chosen = i
  }
  if chosen < 0 then return std.gateway.TESTS_UNTESTED
  settle ()
  let v = views.find { filesystem = data.threads[t].filesystem, branch = data.threads[t].branch }
  if over v revision then return std.gateway.TESTS_MERGED
  let r = ref results[chosen]
  var w = Review { filesystem = r.filesystem, branch = r.branch, base = r.base, revision = revision, run = r.number }
  for b in message { push w.message b }
  var place = -1
  for i in 0..reviews.len { if here reviews[i].filesystem reviews[i].branch t then place = i }
  if place >= 0 then reviews[place] = w else if reviews.len < REVIEWS then push reviews w else return std.gateway.FILES_FULL
  commit reviews
  std.ui.again ()
  r.number
}

-- ---- On the branch's page ----

global shown int

fn text allowed bool, left int -> buffer 512 byte = {
  var t = buffer 512 byte
  if !allowed then {
    data.addtext (ref t) "Agents cannot run anything here. If you let them, an agent can build this branch and run one program from it at a time, "
    data.addtext (ref t) (look.num "" RUNS)
    data.addtext (ref t) " times in all. A run gets"
  } else {
    data.addtext (ref t) "Agents can test this branch. "
    if left == 0 then data.addtext (ref t) "No" else data.addtext (ref t) (look.num "" left)
    data.addtext (ref t) (if left == 1 then " run is left. A run gets" else " runs are left. A run gets")
  }
  data.addtext (ref t) " one minute, 256 MiB of memory and storage that is thrown away. It gets no window, no files and no network, and it cannot install or merge anything."
  t
}

-- A button that takes a person's press alone, as Let Agents Edit does.
fn person key int, label str -> bool = {
  let p = look.pushed key label false
  if p.clicked && p.written then print "home: only a person can press " label "\n"
  p.clicked && !p.written
}

fn view v int = {
  use std.ui
  if !agents.offered v || !agents.allowed v then return
  let i = grantof v
  let left = if i < 0 then 0 else granted[i].left
  ui.box { w = ui.FILL, padx = 20, pady = 8, gap = 8 } {
    ui.para (text (i >= 0) left) look.colors.quiet
    ui.box { row = true, gap = 8 } { buttons v }
  }
}

fn buttons v int = {
  let i = grantof v
  if i < 0 then {
    if person 61 "Let Agents Run Tests" then {
      allow v
      std.ui.again ()
    }
    return
  }
  if look.button 62 "Stop Tests" false then {
    stop v
    std.ui.again ()
  } else if granted[i].left == 0 && person 63 "Allow 20 More" then {
    allow v
    std.ui.again ()
  }
}

-- The second permission in a few words, after what the first one allows.
fn left v int -> buffer 128 byte = {
  let i = grantof v
  var out = buffer 128 byte
  if i < 0 then data.add128 (ref out) ". They cannot run anything. A test run would get one minute, and no window, files or network." else {
    data.add128 (ref out) " and run tests. "
    if granted[i].left == 0 then data.add128 (ref out) "No" else data.add128 (ref out) (look.num "" granted[i].left)
    data.add128 (ref out) (if granted[i].left == 1 then " run is left." else " runs are left.")
  }
  out
}

-- What an agent asked a person to look at.
fn requests pane ref files.Browser, v int = {
  for i in 0..reviews.len {
    let w = ref reviews[i]
    if !of v w.filesystem w.branch w.revision || !wanted (ref reviews[i]) || views.exact v || views.all[v].source != views.PERSONAL then continue
    std.ui.key (200 + i)
    asking pane v w
  }
}

-- The newest results of this branch, or on a review's page those of the
-- revision under review. The rest wait for a click, so that what follows
-- them stays in sight.
const FEW int = 4

global whole bool

fn list pane ref files.Browser, v int = {
  var last = 0
  var shown = 0
  for n in 0..results.len {
    var next = -1
    for i in 0..results.len {
      let r = ref results[i]
      if (last == 0 || r.number < last) && (next < 0 || r.number > results[next].number) then next = i
    }
    if next < 0 then break
    let r = ref results[next]
    last = r.number
    if !of v r.filesystem r.branch r.revision then continue
    shown = shown + 1
    if shown == 1 && !views.exact v && views.all[v].source != views.PERSONAL && !current v r.revision then apartfrom v
    if shown > FEW && !whole then continue
    std.ui.key (100 + n)
    row pane v r
  }
  if shown > FEW && look.button 64 (if whole then "Show Fewer Tests" else "Show All Tests") false then {
    whole = !whole
    std.ui.again ()
  }
}

-- In the conversation the newest run stands for all of them. A request for a
-- review of what the branch has now says itself how its run ended.
fn latest pane ref files.Browser, v int = {
  var newest = -1
  for i in 0..results.len {
    let r = ref results[i]
    if of v r.filesystem r.branch r.revision && (newest < 0 || r.number > results[newest].number) then newest = i
  }
  if newest < 0 || asked (ref results[newest]) && current v results[newest].revision then return
  std.ui.key 100
  row pane v (ref results[newest])
}

fn branchof v int -> str = views.all[views.all[v].source].name

-- A review puts two versions together, and an agent tested only one.
fn apartfrom v int = {
  var text = buffer 512 byte
  data.addtext (ref text) "These tests ran in "
  data.addtext (ref text) (branchof v)
  data.addtext (ref text) ", at the version under review. The result below was not tested."
  std.ui.para text look.colors.quiet
}

-- A page of a revision has what was run at it. A review's name has the
-- branch and the revision that it is of.
fn of v int, filesystem arr 16 byte, branch int, revision std.fs.Digest -> bool = {
  if !std.ap.equal (views.filesystem v) filesystem then return false
  if views.exact v then return std.ap.equal views.all[v].selector.revision revision
  if views.all[v].source == views.PERSONAL then return views.all[v].selector.branch == branch
  data.same views.all[v].review (review.name branch revision)
}

fn current v int, revision std.fs.Digest -> bool = std.ap.equal views.all[v].revision revision

-- The agent's words are apart from what Home says itself, and clipped,
-- since accents can be stacked higher than a line.
fn asking pane ref files.Browser, v int, w ref Review = {
  use std.ui
  ui.box (apart.card true) {
    ui.para (if current v w.revision then "An agent asks you to review this version." else "An agent asks you to review an earlier save of this branch. What was saved here since is not in it.") look.colors.text
    let i = numbered w.run
    if i >= 0 then {
      var text = buffer 512 byte
      data.addtext (ref text) results[i].program
      data.addtext (ref text) " at that version: "
      data.addtext (ref text) (verdict (ref results[i]))
      ui.para text look.colors.quiet
    }
    failures w
    ui.box { w = ui.FILL, pad = 10, radius = 4, color = look.colors.well, clip = true } {
      ui.para w.message look.colors.text
    }
    if review.wanted v && files.button 1 "Review These Changes..." ui.icons.Checkmark true then review.wantat v pane.window w.revision
  }
}

-- The agent chose the run that the request shows, so Home says what else
-- was run at that version on this branch and did not pass.
fn failures w ref Review = {
  var count = 0
  var last = -1
  for i in 0..results.len {
    let r = ref results[i]
    if r.number == w.run || r.passed || r.state == Building || r.state == Running || r.branch != w.branch then continue
    if !std.ap.equal r.filesystem w.filesystem || !std.ap.equal r.revision w.revision then continue
    count = count + 1
    if last < 0 || r.number > results[last].number then last = i
  }
  if last < 0 then return
  var said = buffer 512 byte
  if count == 1 then data.addtext (ref said) "Another run" else data.addtext (ref said) (look.num "" count)
  data.addtext (ref said) (if count == 1 then " at that version did not pass: " else " other runs at that version did not pass. The last was ")
  data.addtext (ref said) results[last].program
  data.addtext (ref said) ", "
  data.addtext (ref said) (verdict (ref results[last]))
  std.ui.para said look.colors.text
}

fn verdict r ref Result -> buffer 64 byte = {
  if r.state == Exited then {
    if r.passed then return look.words (if r.checked then "Passed" else "Ended with code 0")
    if r.code != 0 then return look.num "Ended with code " r.code
    return look.words (if r.checked then "Printed something else" else "Printed too much to check")
  }
  look.words (match r.state {
    Building => "Building..."
    Running => "Running..."
    Faulted => "Crashed"
    Stopped => if r.late then "Stopped after one minute" else "Stopped"
    Rejected => "Did not build"
    Refused => "Not started"
    _ => "Result lost"
  })
}

-- The files of a run that `lang fmt` would change.
fn unformatted r ref Result = {
  var said = buffer 512 byte
  data.addtext (ref said) (look.num "" r.unformatted)
  data.addtext (ref said) (if r.unformatted == 1 then " G file is" else " G files are")
  data.addtext (ref said) " not in the standard layout. This does not change the result."
  std.ui.para said look.colors.quiet
  var listed = 0
  for b in r.paths { if b == 10 then listed = listed + 1 }
  if listed > 0 then std.ui.para r.paths[0..r.paths.len - 1] look.colors.text
  if listed > 0 && listed < r.unformatted then std.ui.para (look.num "And others: " (r.unformatted - listed)) look.colors.quiet
}

fn row pane ref files.Browser, v int, r ref Result = {
  use std.ui
  let open = shown == r.number
  let busy = r.number == job.number
  ui.box { w = ui.FILL, gap = 6 } {
    let p = ui.press 1 { row = true, w = ui.FILL, h = 30, padx = 8, gap = 8, across = ui.Center, radius = 4, hover = look.colors.hover, color = (if open then look.colors.button else 0) } {
      look.icon (if r.passed && r.checked then ui.icons.Checkmark else if r.passed then ui.icons.Circle else if busy then ui.icons.Play else if ended r || r.state == Rejected then ui.icons.Cross else ui.icons.Circle) look.colors.text
      ui.cuttitle r.program look.colors.text ui.Start
      var note = verdict r
      if !views.exact v then {
        if views.all[v].source == views.PERSONAL then data.add (ref note) (if current v r.revision then ", this version" else ", an earlier save") else {
          data.add (ref note) ", in "
          data.add (ref note) (branchof v)
        }
      }
      ui.label note look.colors.quiet 11 false
    }
    if p.clicked then {
      shown = if open then 0 else r.number
      ui.again ()
    }
    if busy && files.button 2 "Stop This Test" ui.icons.Stop false then cancel ()
    if let w = wish then {
      if w.view == v && std.ap.equal w.program r.program then ui.para "Starting..." look.colors.quiet
    } else if !taken () && retestable v && newest r && (!current v r.revision || !(ended r || r.state == Rejected)) && person 4 "Test This Version" then again v r.program
    if !open then return
    ui.box { w = ui.FILL, padx = 8, gap = 6 } {
      if r.state == Exited then ui.para (if r.passed && r.checked then "It ended with code 0 and printed what its source says." else if r.passed then "Its source does not say what it should print." else if r.code == 0 && r.checked then "It ended with code 0, but its source says that it prints something else." else "This is not a pass.") look.colors.quiet
      if r.text.len > 0 then ui.box { w = ui.FILL, pad = 10, radius = 4, color = look.colors.well, clip = true } {
        ui.para r.text look.colors.text
      }
      if r.text.len == 0 && !r.cut && ended r then ui.para "It printed nothing." look.colors.quiet
      if r.cut then ui.para (if r.state == Rejected || r.state == Refused then "There is more than is shown here." else "It printed more than is shown here.") look.colors.quiet
      if r.unformatted > 0 then unformatted r
      if !views.exact v && files.button 3 "Its Files" ui.icons.File false then {
        let i = projects.find r.filesystem
        let made = if i < 0 then -1 else projects.reveal i r.revision
        if made >= 0 then files.reveal pane (views.top made)
      }
    }
  }
}

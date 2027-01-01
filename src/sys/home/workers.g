-- Work on Playbit's machines for the account that is signed in. This
-- coroutine alone talks to the hosting service and decides what is asked of
-- it. A tool gets a std.compute.Grant, which is good for one worker.
--
-- A job is committed before each request that could start something. When
-- an answer is lost, the job is looked up under the account that asked, and
-- nothing is started again.

const SIZE str = "small"
const CPUS int = 1
const MEMORY int = 256
const MINUTES int = 10

-- The worker's Garden, which holds the test by its full name.
const SYSTEM str = "worker"

const TEST str = "tests.hello.main"

-- Its file, which says what it writes.
const SOURCE str = "tests.hello"

-- Granted waits for the tool to ask. What is Wanted may have reached the
-- service. Held has a worker. Over has none any more, and Refused never had.
type Have = enum#u32 Granted#0 | Wanted#1 | Held#2 | Over#3 | Refused#4

-- Sent may have reached the worker. Never surely did not. Lost is what
-- nobody can tell any more.
type Ran = enum#u32 Unsent#0 | Sent#1 | Never#2 | Finished#3 | Lost#4

-- request and launch are what the service knows these two by, whatever
-- becomes of the conversation. before ends the person's permission to get
-- a worker, in milliseconds since 1970. name is the program's. number is of its
-- row among a branch's tests (sending), and zero for the test that Home has.
-- lines are what its source says that it prints, all of it when known.
type Job = rec
  account hosting.Id,
  request hosting.Id,
  launch hosting.Id,
  before int,
  have Have,
  why std.compute.Refusal,
  ran Ran,
  release bool,
  worker hosting.Allocation,
  result std.compute.Result,
  project arr 16 byte,
  saving Saving,
  root arr 32 byte,
  hash arr 32 byte,
  want buffer std.compute.OUTPUT byte deprecated,
  name buffer 128 byte,
  number int,
  lines buffer versions.lines.MAX byte,
  known bool,
  checked bool,
  passed bool

-- Whether the project has the result. The job keeps it until then.
type Saving = enum#u32 Unsaved#0 | Saved#1

-- One unfinished job an account. The rest are for the page to show.
const LIMIT int = 8

persist jobs buffer LIMIT Job

fn finished j ref Job -> bool = (j.have == Over || j.have == Refused) && j.ran != Sent

-- The unfinished job of the account that is signed in, or -1. It stays the
-- current one while the conversation is down.
fn current -> int = {
  for i in 0..jobs.len { if same jobs[i].account who && !finished (ref jobs[i]) then return i }
  -1
}

fn find request hosting.Id -> int = {
  for i in 0..jobs.len { if std.ap.equal jobs[i].request request then return i }
  -1
}

fn numbered number int -> int = {
  for i in 0..jobs.len { if jobs[i].number == number then return i }
  -1
}

fn pending -> bool = {
  for i in 0..jobs.len { if !finished (ref jobs[i]) then return true }
  false
}

-- ---- The conversation ----

-- What the access point's client answers to a request for the service. The
-- The keeper alone uses the ends in here and in line. Everybody else
-- changes what it goes by and wakes it.
type Shared = rec
  door opt wchan std.service.Open,
  wake opt wchan bool,
  woken opt rchan bool,
  asks opt rchan std.compute.Ask,
  tool opt cell

global shared Shared

-- Home's loop sleeps until something comes. The keeper runs beside it and
-- says here that the page has changed.
global news opt rchan bool

global telling opt wchan bool

-- Once, before the keeper starts and before the loop first waits.
fn open = {
  let wake, woken = channel bool 1
  shared.wake = Some wake
  shared.woken = Some woken
  let changed, seen = channel bool 1
  telling = Some changed
  news = Some seen
}

fn redraw = {
  std.ui.again ()
  select {
    send telling true _ => { }
    default => { }
  }
}

global line std.service.Conversation
global reply hosting.Reply

-- The account's generation in this boot, as Home last heard it, and the
-- one that the keeper works for. Zero is signed out.
global generation u64

global serving u64

-- The account of the serving generation once the access point said it.
global who hosting.Id

-- Whether Home was given the way to the service at all.
global offered bool

global connected bool

-- The last try to reach the service failed. The keeper hangs up between two
-- questions as well, which is no trouble.
global away bool

-- The service's workers for this account. They are its inventory, which
-- says nothing about which instances the access point sees.
global rows buffer hosting.ROWS hosting.Allocation

global listed bool
global shown bool

-- When the whole inventory was read last.
global looked MonoTime

-- Whether rows are of this account and not only of nobody yet.
global known bool

-- The job whose tool holds the grant, and whether it asked for the run.
global given bool

global grant hosting.Id
global running bool

type Waiting = rec busy bool, op std.compute.Op, reply opt wchan std.compute.Answer

global waiting arr 8 Waiting

-- The worker that a person ended, and the boot that was on screen.
type Doomed = rec some bool, worker hosting.Id, boot hosting.Id

global doomed Doomed
global stale bool

const PATIENCE Duration = 10sec

-- How long to wait before looking at a worker again. A test looks sooner.
global pace Duration = 1sec

fn now -> int = int (walltime () / 1000000)
fn same a hosting.Id, b hosting.Id -> bool = std.ap.equal a b

fn poke = {
  select {
    send shared.wake true _ => { }
    default => { }
  }
}

-- Another account, or none. What the last one was shown goes at once. Its
-- job stays and waits for that account.
fn account number u64 = {
  if number == generation then return
  generation = number
  forget ()
  poke ()
  std.ui.again ()
}

fn forget = {
  trim rows
  known = false
  listed = false
  doomed = Doomed { }
  stale = false
  failed = false
}

fn hangup = {
  line = std.service.Conversation { }
  connected = false
  listed = false
}

-- Take the grant back. The tool ends with its cell.
fn revoke = {
  shared.asks = None
  shared.tool = None
  given = false
  running = false
  for i in 0..waiting.len { waiting[i] = Waiting { } }
}

-- A conversation for the account of this moment, or why there is none.
fn connect = {
  let answer, opened = channel std.service.Conversation 1
  let asked = select {
    send shared.door std.service.Open { serving, answer } ok => ok
    default => false
  }
  let deadline = monotime () + PATIENCE
  hangup ()
  while asked && serving == generation {
    select {
      recv opened conversation => {
        if let c = conversation then line = c
        break
      }
      recv shared.woken _ => { }
      until deadline => break
    }
  }
  let zero = arr 16 byte
  if line.door != std.service.Opened then return
  if serving != generation || same line.account zero || !same who zero && !same who line.account then {
    hangup ()
    line.door = std.service.Changed
    return
  }
  who = line.account
  connected = true
}

-- One request and its answer. Silent when none came, and then nobody here
-- knows whether the request arrived. Begun has the first state of
-- something that goes on. The service would tell each state up to the
-- last, but this keeper has to hear its tool meanwhile, so it hangs up and
-- asks again later.
type Heard = enum#u32 Silent#0 | Begun#1 | Whole#2

fn exchange kind u32, request arr byte -> Heard = {
  let deadline = monotime () + PATIENCE
  let goes = kind == hosting.ACQUIRE || kind == hosting.LAUNCH || kind == hosting.RELEASE
  hosting.expect (ref reply) kind
  var good = select {
    send line.tx request ok => ok
    until deadline => false
  }
  while good && !reply.over && serving == generation {
    select {
      recv line.rx bytes => good = if let some = bytes then hosting.take (ref reply) some else false
      recv shared.woken _ => { }
      until deadline => good = false
    }
    if good && goes && !reply.over && serving == generation && (reply.rows.len > 0 || started ()) then {
      hangup ()
      return Begun
    }
  }
  if good && reply.over && serving == generation then return Whole
  hangup ()
  Silent
}

fn started -> bool = if let _ = reply.launched then true else false

-- ---- What comes next ----

type Step = enum#u32 Nothing#0 | List#1 | Acquire#2 | Launch#3 | Collect#4 | Inspect#5 | Release#6 | End#7 | Push#8

-- The service said that the launch is over. Its output is there to fetch.
global told bool

fn live a ref hosting.Allocation -> bool = a.state == hosting.Booting || a.state == hosting.Ready

-- Without its tool a job is only brought to an end. A program that may be
-- running gets to finish, because its outcome is what the job was for.
fn leaving j ref Job -> bool = j.release || !(given && same grant j.request) && j.ran != Sent

fn plan -> Step = {
  if !listed then return List
  if doomed.some then return End
  let i = current ()
  if i < 0 then return if shown then List else Nothing
  let j = ref jobs[i]
  match j.have {
    Granted => if leaving j then Acquire else if shown then List else Nothing
    Wanted => Acquire
    Held => {
      if !live (ref j.worker) then return Inspect
      if leaving j then return Release
      if j.worker.state == hosting.Booting then return Inspect
      if j.ran == Unsent && running then return if stored then Launch else Push
      if shown && monotime () - looked > pace * 5 then return List
      if j.ran == Sent && told then Collect else Inspect
    }
    Over | Refused => Collect
  }
}

-- False when the conversation ended before the answer.
fn act step Step -> bool = {
  let i = current ()
  match step {
    List => {
      if exchange hosting.LIST (hosting.list ()) != Whole then return false
      if reply.result != hosting.OK then {
        hangup ()
        return false
      }
      trim rows
      for r in 0..reply.rows.len { learn (ref reply.rows[r]) }
      listed = true
      looked = monotime ()
      known = true
    }
    Acquire => return acquire i
    Launch => return launch i
    Push => return deliver i
    Collect => return collect i
    Inspect => return inspect i
    Release => {
      let worker = jobs[i].worker.id
      if exchange hosting.RELEASE (hosting.release worker) == Silent then return false
      if reply.rows.len > 0 then learn (ref reply.rows[reply.rows.len - 1])
    }
    End => return end ()
    Nothing => { }
  }
  true
}

-- The job and its request were committed with the grant. After a lost
-- answer the inventory was read first, so what is asked for again here is
-- not there. The same request never gets a second worker.
fn acquire i int -> bool = {
  use std.compute
  let j = ref jobs[i]
  if leaving j || now () > j.before then return refused i compute.Expired
  let request = j.request
  if exchange hosting.ACQUIRE (hosting.acquire request SIZE SYSTEM (MINUTES * 60)) == Silent then return false
  let last = reply.rows.len - 1
  if last >= 0 && same reply.rows[last].request request then {
    learn (ref reply.rows[last])
    return true
  }
  refused i (if reply.result == hosting.E_LIMIT then compute.Quota else if reply.result == hosting.E_BUSY then compute.Capacity else if reply.result == hosting.E_REFUSED then compute.Denied else compute.Failed)
}

fn refused i int, why std.compute.Refusal -> bool = {
  jobs[i].have = Refused
  jobs[i].why = why
  commit jobs
  true
}

-- Once, and never again. The commit comes first, so a launch that nobody
-- answered for is asked after and not repeated.
fn launch i int -> bool = {
  let j = ref jobs[i]
  j.ran = Sent
  commit jobs
  match exchange hosting.LAUNCH (hosting.launch j.worker.id j.worker.boot j.launch j.hash j.name) {
    Silent => return false
    Begun => glance i
    Whole => if reply.result != hosting.OK then unfit i else settle i
  }
  true
}

-- The state of the launch came without all of the answer. What a finished
-- one wrote is asked for on its own.
fn glance i int = if let l = reply.launched then {
  if same l.request jobs[i].launch && l.state == hosting.Completed then told = true else settle i
}

-- The worker will not run it.
fn unfit i int = {
  jobs[i].ran = Never
  jobs[i].why = std.compute.Failed
  jobs[i].release = true
  commit jobs
}

-- ---- The program ----

-- Home builds the test before it asks for a worker, so one that does not
-- build costs nothing. Source gives the root that main has, and then the
-- test's source and the binary at exactly that root.
type Build = enum#u32 Unbuilt#0 | Needed#1 | Building#2 | Built#3 | Unbuildable#4

global build Build

const PROGRAM int = 262144

global program buffer PROGRAM byte
global root arr 32 byte
global hash arr 32 byte
global reason buffer 128 byte

-- The program's name, and what its source says that it writes. That is all
-- of it when wholly.
global name buffer 128 byte

global want buffer versions.lines.MAX byte
global wholly bool

-- The worker of the current job has the program.
global stored bool

-- A test gives Home its program, where Source has nothing to build with.
global supplied bool

fn supply bytes str, source str = {
  begun TEST
  let _ = says source
  receive bytes
  built 0 ""
  supplied = true
}

-- The next binary comes.
fn begun program_name str = {
  trim name
  data.add128 (ref name) program_name
  wholly = false
  trim program
  trim reason
  trim want
  build = Building
}

-- False when the source says more than a log can hold.
fn says source str -> bool = {
  var lines = buffer byte
  if !versions.lines.said source (ref lines) then return false
  trim want
  for b in lines { push want b }
  wholly = true
  true
}

fn receive bytes str = for b in bytes {
  if program.len < PROGRAM then push program b else build = Unbuildable
}

fn built result int, why str = {
  for b in why { if reason.len < 128 && b >= 32 then push reason b }
  if result == 0 && build == Building && program.len > 0 then {
    hash = sha256 program
    build = Built
  } else build = Unbuildable
  poke ()
}

-- Bytes in one record, and in one message.
const PIECE int = 32768

const MESSAGE int = 2048

-- Put the program into the worker. The same bytes twice are one binary, so
-- after a lost answer this starts over.
fn deliver i int -> bool = {
  let j = ref jobs[i]
  if exchange hosting.CONNECT (hosting.connect j.worker.id j.worker.boot) == Silent then return false
  if reply.result != hosting.OK then {
    if reply.result == hosting.E_BUSY then {
      hangup ()
      return false
    }
    unfit i
    return true
  }
  var pos = 0
  var said = hosting.Taken
  while said == hosting.Taken && pos < program.len {
    said = piece pos
    pos = pos + PIECE
  }
  hangup ()
  if said == hosting.Coming then return false
  stored = said == hosting.Stored
  if !stored then unfit i
  true
}

-- Coming when the conversation ended before the answer.
fn piece pos int -> hosting.Pushed = {
  let end = hosting.smaller (pos + PIECE) program.len
  let deadline = monotime () + PATIENCE
  var next = pos - 1
  while next < end {
    let stop = hosting.smaller (next + MESSAGE) end
    let bytes = if next < pos then hosting.piece program.len pos (end - pos) else copy program[next..stop]
    let good = select {
      send line.tx bytes ok => ok
      until deadline => false
    }
    if !good || serving != generation then return hosting.Coming
    next = if next < pos then pos else stop
  }
  var heard = buffer 128 byte
  loop {
    let bytes = select {
      recv line.rx some => some
      recv shared.woken _ => Some (copy heard[0..0])
      until deadline => None
    }
    let more = if let b = bytes then b else return hosting.Coming
    if serving != generation || heard.len + more.len > 128 then return hosting.Coming
    for b in more { push heard b }
    let said = hosting.pushed heard hash
    if said != hosting.Coming then return said
  }
}

-- The launch is not there. While the worker lives it could still be on
-- its way, so only the end of the worker makes that certain.
fn collect i int -> bool = {
  let j = ref jobs[i]
  if exchange hosting.OUTCOME (hosting.collect j.worker.id j.launch) != Whole then return false
  if reply.result == hosting.OK then settle i else missing i
  true
}

-- The service has no such launch. While the worker lives it could still be
-- on its way, so only the end of the worker makes that certain.
fn missing i int = {
  if jobs[i].have == Over then {
    jobs[i].ran = Never
    jobs[i].why = std.compute.Failed
  } else jobs[i].release = true
  commit jobs
}

fn settle i int = {
  let j = ref jobs[i]
  let l = if let launched = reply.launched then launched else return
  if !same l.request j.launch then return
  match l.state {
    hosting.Waiting | hosting.Pending => return
    hosting.Completed => {
      use std.compute versions.lines
      j.ran = Finished
      j.result.end = if l.code == -1 then compute.Stopped else if l.code == -2 then compute.Faulted else compute.Exited
      j.result.code = l.code
      j.result.lost = hosting.unlogged (ref reply)
      let checked, passed = lines.judged l.code (!reply.cut && !j.result.lost) j.known j.lines reply.own
      j.checked = checked
      j.passed = passed
      let start = lines.tail reply.output compute.OUTPUT
      j.result.cut = reply.cut || start > 0
      trim j.result.output
      for b in reply.output[start..reply.output.len] { push j.result.output b }
      j.result.said = if j.result.end != compute.Exited || !checked then compute.Unchecked else if lines.same j.lines reply.own then compute.Same else compute.Other
    }
    hosting.Unknown => j.ran = Lost
    hosting.Refused | hosting.Never => j.ran = Never
  }
  commit jobs
}

-- The service has no such worker any more, and with it nothing to ask.
fn inspect i int -> bool = {
  let worker = jobs[i].worker.id
  if exchange hosting.INSPECT (hosting.inspect worker) != Whole then return false
  if reply.result == hosting.OK && reply.rows.len == 1 && same reply.rows[0].id worker then {
    learn (ref reply.rows[0])
    if jobs[i].ran != Sent then return true
    if let l = reply.launched then {
      if same l.request jobs[i].launch then {
        glance i
        return true
      }
    }
    missing i
    return true
  }
  jobs[i].have = Over
  if jobs[i].ran == Sent then jobs[i].ran = Lost
  commit jobs
  true
}

-- Only what was on screen. A worker that started again since is another
-- boot, which nobody chose to end. One that was still starting had no boot
-- to show, and any that it has now will do. The press stays until it is
-- answered.
fn end -> bool = {
  let chosen = doomed
  if exchange hosting.INSPECT (hosting.inspect chosen.worker) != Whole then return false
  let there = reply.result == hosting.OK && reply.rows.len == 1 && same reply.rows[0].id chosen.worker && (same chosen.boot (arr 16 byte) || same reply.rows[0].boot chosen.boot)
  if there && live (ref reply.rows[0]) then {
    let i = find reply.rows[0].request
    if i >= 0 then {
      jobs[i].release = true
      commit jobs
    }
    if exchange hosting.RELEASE (hosting.release chosen.worker) == Silent then return false
    if reply.rows.len > 0 then learn (ref reply.rows[reply.rows.len - 1])
  }
  doomed = Doomed { }
  stale = !there
  listed = false
  true
}

-- What the service says of a worker goes into its job and its row. A
-- worker that this Home had given up on is not left running. The person
-- agreed to the size on the page and to no more.
fn learn a ref hosting.Allocation = {
  var r = 0
  while r < rows.len && !same rows[r].id a.id { r = r + 1 }
  if r < rows.len then rows[r] = copy a else if r < hosting.ROWS then push rows (copy a)
  let i = find a.request
  if i < 0 || !same jobs[i].account who then return
  let j = ref jobs[i]
  j.worker = copy a
  if a.state != hosting.Ended then {
    if j.have == Held then return
    if j.have == Over || j.have == Refused then j.release = true
    j.have = Held
    if j.ran == Unsent && (int a.cpus > CPUS || a.memory > MEMORY * 1048576) then return unfit i
  } else {
    if j.have == Over then return
    j.why = if a.ready == 0 then std.compute.Failed else std.compute.Spent
    j.have = Over
  }
  commit jobs
}

-- ---- The grant ----

-- A question from the tool. It can wait for eight answers. One more does
-- nothing, and the answer says no more than that.
fn hear question opt std.compute.Ask = {
  use std.compute
  let ask = if let q = question then q else {
    revoke ()
    return
  }
  let i = find grant
  if i < 0 then return
  let tx = clone ask.reply
  var w = 0
  while w < waiting.len && waiting[w].busy { w = w + 1 }
  if w == waiting.len then {
    let full = if ask.op == compute.Run && (running || jobs[i].ran == Sent) then compute.Unknown else compute.Refused { compute.Busy }
    select {
      send tx (if let said = verdict ask.op (ref jobs[i]) then said else full) _ => { }
      default => { }
    }
    return
  }
  waiting[w] = Waiting { true, ask.op, Some tx }
  if ask.op == compute.Acquire && jobs[i].have == Granted then jobs[i].have = Wanted
  if ask.op == compute.Run && jobs[i].have != Granted then running = true
  if ask.op == compute.Release && !jobs[i].release then {
    jobs[i].release = true
    commit jobs
  }
}

fn verdict op std.compute.Op, j ref Job -> opt std.compute.Answer = {
  use std.compute
  match op {
    compute.Acquire => {
      if j.have == Refused then return Some compute.Refused { j.why }
      if j.have == Over then return Some compute.Refused { j.why }
      if j.release then return Some compute.Refused { compute.Spent }
      if j.have == Held && j.worker.state == hosting.Ready then Some compute.Ready else None
    }
    compute.Run => {
      if j.ran == Finished then return Some compute.Done { j.result }
      if j.ran == Lost then return Some compute.Unknown
      if j.have == Granted then return Some compute.Refused { compute.Denied }
      if j.ran == Never || j.have == Refused || j.have == Over && j.ran == Unsent then return Some compute.Refused { j.why }
      if j.release && j.ran == Unsent then Some compute.Refused { compute.Spent } else None
    }
    compute.Release => if finished j then Some compute.Released else None
  }
}

fn answer = {
  if !given then return
  let i = find grant
  if i < 0 then return
  for w in 0..waiting.len {
    if waiting[w].busy then if let said = verdict waiting[w].op (ref jobs[i]) then {
      select {
        send waiting[w].reply said _ => { }
        default => { }
      }
      waiting[w] = Waiting { }
    }
  }
}

-- ---- The keeper ----

-- Whether there is a reason to talk to the service. Another account's job
-- is none, once it is known whose turn it is.
fn wanted -> bool = {
  if serving == 0 || !offered then return false
  shown || wish.waits || doomed.some || (if same who (arr 16 byte) then pending () else current () >= 0)
}

-- What init gave Home, before the keeper runs.
fn offer door wchan std.service.Open = {
  shared.door = Some door
  offered = true
}

fn keeper = {
  var delay = pace
  var due = monotime ()
  loop {
    if serving != generation then {
      serving = generation
      who = arr 16 byte
      hangup ()
      revoke ()
      told = false
      away = false
      delay = pace
      due = monotime ()
    }
    if wish.waits then begin ()
    if unwritten then {
      unwritten = false
      commit jobs
    }
    answer ()
    let active = wanted ()
    if connected && !active then hangup ()
    let step = if active && connected then plan () else Nothing
    let idle = !active || connected && step == Nothing
    if !idle && (due <= monotime () || hurried step) then {
      let ok = if connected then act step else {
        connect ()
        connected
      }
      away = !ok
      if !ok then {
        due = monotime () + delay
        delay = if delay < pace * 16 then delay * 2 else pace * 30
      } else if step != Nothing then {
        due = monotime () + (if step == List && current () < 0 then pace * 5 else pace)
        delay = pace
      }
      redraw ()
      continue
    }
    select {
      recv shared.woken _ => { }
      recv shared.asks question => hear question
      recv line.rx _ => hangup ()
      until (if idle then None else Some due) => { }
    }
  }
}

-- What a person or the tool waits for is not held back by the pace of
-- looking. Each of these changes the job, so none repeats by itself.
fn hurried step Step -> bool = step == Acquire || step == Launch || step == Push || step == End

-- ---- What a person does ----

-- Permission for one worker of the account that was on screen.
fn issue seen u64, project arr 16 byte, number int -> opt std.compute.Grant = {
  if seen != generation || serving != generation || !connected || !listed || current () >= 0 || build != Built then return None
  var ids = arr 32 byte
  if !randombytes ids then return None
  var job = Job { account = who, project = project, before = now () + MINUTES * 60000, root = root, hash = hash, name = name, number = number, lines = want, known = wholly }
  std.blit job.request[0..16] ids[0..16]
  std.blit job.launch[0..16] ids[16..32]
  let slot = place ()
  if slot < 0 then return None
  revoke ()
  if slot == jobs.len then push jobs job else jobs[slot] = job
  commit jobs
  let asks, asked = channel std.compute.Ask 1
  shared.asks = Some asked
  grant = job.request
  given = true
  told = false
  stored = false
  poke ()
  Some std.compute.Grant { asks }
}

-- What a press asks for. The keeper takes it, since only it changes jobs. A
-- page that waited for a commit would also copy all that draws it.
type Wish = rec
  waits bool,
  seen u64,
  project arr 16 byte,
  deadline MonoTime,
  number int

-- A build and a slow line both fit in here.
const WISH Duration = 300sec

global wish Wish

-- The last press started nothing.
global failed bool

-- A job changed outside the keeper's own steps.
global unwritten bool

fn start seen u64, project arr 16 byte = {
  wish = Wish { true, seen, project, monotime () + WISH, 0 }
  failed = false
  if !supplied && build != Building then build = Unbuilt
  poke ()
}

-- The same for the program that Home built last (sending), whose result
-- goes to the row with this number.
fn send number int = {
  wish = Wish { waits = true, seen = generation, deadline = monotime () + WISH, number = number }
  failed = false
  poke ()
}

-- One tool with one grant.
fn begin = {
  if wish.seen == generation && build != Built && build != Unbuildable then {
    if build == Unbuilt then {
      build = Needed
      redraw ()
    }
    return
  }
  if wish.seen == generation && build == Built && !listed && monotime () < wish.deadline then return
  let w = wish
  wish = Wish { }
  if let permission = issue w.seen w.project w.number then shared.tool = spawn cell std.compute.once permission else failed = w.seen == generation
  redraw ()
}

-- The project has the result of job k.
fn kept k int = {
  jobs[k].saving = Saved
  unwritten = true
  poke ()
}

-- Where the next job goes: a place of its own, or that of the oldest one
-- that is finished, or -1.
fn place -> int = {
  if jobs.len < LIMIT then return jobs.len
  var oldest = -1
  for i in 0..jobs.len {
    if finished (ref jobs[i]) && (oldest < 0 || jobs[i].before < jobs[oldest].before) then oldest = i
  }
  oldest
}

fn stop worker hosting.Id, boot hosting.Id = {
  if doomed.some then return
  doomed = Doomed { true, worker, boot }
  stale = false
  poke ()
}

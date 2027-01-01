-- A hosting service in memory, for tests. It speaks playbit.host/1 on the
-- Channels that the access point's client would hand over, and it fails
-- where it is told to.
type Worker = rec
  account sys.hosting.Id,
  row sys.hosting.Allocation,
  launch opt sys.hosting.Launched,
  binary opt arr 32 byte,
  released bool

type Wire = rec out wchan arr byte

-- What goes wrong. before loses the next request of that kind and after
-- loses its answer. Each ends the conversation once.
type Fault = rec before u32, after u32, refuse int

global workers buffer 8 Worker
global fault Fault

-- The account that is signed in, as the access point would say it.
global account sys.hosting.Id

-- The request that is carried out and never answered, for a Home that stops
-- there, and whether it came.
global holds u32

global held bool

-- How often the worker's port is busy before it is free, and in which
-- conversation it was last. The client has to hang up before it asks again,
-- since that is what makes it wait.
global busy int

global taken int

-- Whether a program is over before its launch is answered.
global hasty bool

-- Whether a worker is larger than what was asked for.
global large bool

-- Whether a worker gets ready and a program ends by itself.
global boots bool = true

global ends bool = true
global fate sys.hosting.Progress = sys.hosting.Completed
global code int

-- Whether a program wrote nothing, and whether its log was not kept.
global mute bool

global dropped bool

const WORDS str = "hello from a worker\n"

-- What a program wrote instead, if anything.
global words buffer 256 byte

-- The guest starts again when it has the program.
global restarts bool

-- What was asked, by kind, and how many conversations there were.
global asked arr 8 int

global opened int

fn reset = {
  trim workers
  fault = Fault { }
  boots = true
  large = false
  ends = true
  fate = sys.hosting.Completed
  code = 0
  past = 0
  mute = false
  dropped = false
  trim words
  restarts = false
  hasty = false
  busy = 0
  taken = 0
  holds = 0
  held = false
  asked = arr 8 int
  opened = 0
}

fn stamp n int -> sys.hosting.Id = {
  var id = arr 16 byte
  if !randombytes id then panic "no random bytes\n"
  id[0] = byte (n + 1)
  id
}

-- One conversation after another, as the access point's client has them.
fn serve doors rchan std.service.Open = {
  loop {
    let open = if let o = recv doors then o else return
    opened = opened + 1
    let tx, requests = channel arr byte 4
    let answers, rx = channel arr byte 4
    let mine = account
    let _ = send open.reply std.service.Conversation { std.service.Opened, mine, Some tx, Some rx }
    var wire = Wire { answers }
    converse mine requests (ref wire)
  }
}

-- What goes on is told as far as it is, and the answer stays open until
-- the client hangs up.
fn converse mine sys.hosting.Id, requests rchan arr byte, answers ref Wire = {
  loop {
    use sys.hosting
    let request = if let r = recv requests then r else return
    let kind = load u32 request 0
    if kind == 0 || kind > 7 || int (load u32 request 4) != request.len - 8 then return
    asked[int kind] = asked[int kind] + 1
    if fault.before == kind then {
      fault.before = 0
      return
    }
    let result = apply mine kind request answers (fault.after != kind && holds != kind)
    if holds == kind then {
      held = true
      let _ = recv requests
      return
    }
    if fault.after == kind then {
      fault.after = 0
      return
    }
    if kind == hosting.CONNECT && result == hosting.OK then {
      say answers hosting.DONE (encode hosting.Done { kind, 0 })
      guest (ref workers[locate mine request[8..24]]) (clone requests) answers
      return
    }
    if result == GOES then {
      if let _ = recv requests then panic "a request before the last answer was over\n"
      return
    }
    say answers hosting.DONE (encode hosting.Done { kind, i32 result })
  }
}

const GOES int = -1

-- The worker's own gateway, as far as a PUSH needs one.
fn guest w ref Worker, requests rchan arr byte, answers ref Wire = {
  var binary = buffer 262144 byte
  var head = buffer 24 byte
  var left = 0
  loop {
    let bytes = if let b = recv requests then b else return
    for b in bytes {
      if left == 0 then {
        push head b
        if head.len < 24 then continue
        left = int (load u32 head 4) - 16
        assert load u32 head 0 == sys.hosting.PUSH && left > 0 && load int head 16 == binary.len && load int head 8 >= binary.len + left
        continue
      }
      push binary b
      left = left - 1
      if left > 0 then continue
      let last = binary.len == load int head 8
      trim head
      if last then {
        w.binary = Some (sha256 binary)
        say answers sys.hosting.AGENT_BINARY (encode std.gateway.Binary { hash = sha256 binary, size = u64 binary.len })
      }
      say answers sys.hosting.AGENT_DONE (encode std.gateway.Done { kind = sys.hosting.PUSH, result = (if last then 0 else sys.hosting.MORE) })
      if last then trim binary
    }
  }
}

-- A record in pieces that end where no field does.
fn say answers ref Wire, kind u32, body str = {
  var head = arr 8 byte
  store head 0 kind
  store head 4 (u32 body.len)
  let _ = send answers.out (copy head[0..3])
  let _ = send answers.out (copy head[3..8])
  let half = body.len / 2 + 1
  let _ = send answers.out (copy body[0..half])
  if half < body.len then { let _ = send answers.out (copy body[half..body.len]) }
}

fn locate mine sys.hosting.Id, id str -> int = {
  for i in 0..workers.len {
    if std.ap.equal workers[i].row.id id && std.ap.equal workers[i].account mine then return i
  }
  -1
}

fn wall -> int = int (walltime () / 1000000)

-- Time passes only when somebody looks, so a test does not wait for it.
fn pass w ref Worker = {
  use sys.hosting
  if w.row.state == hosting.Booting && boots then {
    w.row.state = hosting.Ready
    w.row.boot = stamp 100
    w.row.ready = wall ()
  }
  if let l = w.launch then {
    var launched = l
    if launched.state == hosting.Pending && ends then {
      launched.state = fate
      launched.code = code
      launched.flags = 1
      launched.ended = wall ()
      w.launch = Some launched
    }
  }
  if w.row.state == hosting.Stopping then w.row.state = hosting.Ended
}

fn close w ref Worker, why u32 = {
  use sys.hosting
  if w.row.state == hosting.Stopping || w.row.state == hosting.Ended then return
  w.row.state = hosting.Stopping
  w.row.reason = why
  w.row.ended = wall ()
  if w.row.ready > 0 then {
    w.row.cpums = int w.row.cpus * (w.row.ended - w.row.ready)
    w.row.byteseconds = w.row.memory * (w.row.ended - w.row.ready) / 1000
  }
  if let l = w.launch then {
    var launched = l
    if launched.state == hosting.Pending then launched.state = hosting.Unknown
    w.launch = Some launched
  }
}

fn row answers ref Wire, w ref Worker, heard bool = if heard then say answers sys.hosting.ALLOCATION (encode w.row)

fn apply mine sys.hosting.Id, kind u32, request str, answers ref Wire, heard bool -> int = {
  use sys.hosting std.ap
  if kind == hosting.LIST then {
    for i in 0..workers.len {
      if ap.equal workers[i].account mine then {
        pass (ref workers[i])
        row answers (ref workers[i]) heard
      }
    }
    return hosting.OK
  }
  if kind == hosting.ACQUIRE then {
    let q = try decode hosting.Acquire request
    var slot = 0
    while slot < workers.len && !(ap.equal workers[slot].account mine && ap.equal workers[slot].row.request q.request) {
      slot = slot + 1
    }
    if slot == workers.len then {
      if fault.refuse != 0 then return fault.refuse
      add mine q.request (int q.seconds)
    }
    row answers (ref workers[slot]) heard
    return if workers[slot].row.state == hosting.Booting then GOES else hosting.OK
  }
  let i = locate mine request[8..24]
  if i < 0 then return hosting.E_NONE
  let w = ref workers[i]
  pass w
  if kind == hosting.INSPECT then {
    row answers w heard
    if let l = w.launch then if heard then say answers hosting.LAUNCHED (encode l)
    return hosting.OK
  }
  if kind == hosting.RELEASE then {
    w.released = true
    close w hosting.RELEASED
    row answers w heard
    return if w.row.state == hosting.Ended then hosting.OK else GOES
  }
  if kind == hosting.CONNECT then {
    if w.row.state != hosting.Ready then return hosting.E_ENDED
    assert taken != opened
    if busy > 0 then {
      busy = busy - 1
      taken = opened
      return hosting.E_BUSY
    }
    return if ap.equal w.row.boot request[24..40] then hosting.OK else hosting.E_STALE
  }
  if kind == hosting.LAUNCH then {
    let q = try decode hosting.Launch request
    if w.row.state != hosting.Ready then return hosting.E_ENDED
    if restarts then w.row.boot = stamp 101
    if !ap.equal w.row.boot q.boot then return hosting.E_STALE
    if let _ = w.launch then return hosting.E_SPENT
    let here = if let binary = w.binary then ap.equal binary q.hash else false
    if !here then panic "a launch of a program that is not in the worker\n"
    w.launch = Some hosting.Launched { allocation = q.allocation, boot = q.boot, request = q.request, state = hosting.Pending, accepted = wall () }
    if hasty then pass w
  }
  let l = if let launched = w.launch then launched else return hosting.E_NONE
  if !ap.equal l.request request[request.len - (if kind == hosting.LAUNCH then 288 else 16)..request.len - (if kind == hosting.LAUNCH then 272 else 0)] then return hosting.E_NONE
  if heard then say answers hosting.LAUNCHED (encode l)
  if l.state == hosting.Waiting || l.state == hosting.Pending then return GOES
  if l.state == hosting.Completed && heard && !dropped then {
    var kept = log (if words.len > 0 then words[0..words.len] else WORDS)
    if mute then store kept 0 0
    say answers hosting.OUTPUT kept[0..(if mute then hosting.HEAD else kept.len)]
  }
  hosting.OK
}

-- A log with one line in it, and as many before it as past says.
global past int

fn log text str -> buffer 288 byte = {
  var out = buffer 288 byte
  for _ in 0..288 { push out 0 }
  store out 0 (past + 1)
  store out 24 (u32 text.len)
  std.blit out[28..28 + text.len] text
  out
}

fn add mine sys.hosting.Id, request sys.hosting.Id, seconds int = {
  let begun = wall ()
  var row = sys.hosting.Allocation { id = stamp workers.len, request = request, state = sys.hosting.Booting, cpus = 1, memory = (if large then 536870912 else 268435456) }
  row.size = sys.hosting.text "small"
  row.system = sys.hosting.text "tests"
  row.created = begun
  row.deadline = begun + seconds * 1000
  push workers Worker { account = mine, row = row }
}

-- The connection owner serializes OPEN and account admission. Its only
-- externally issued capabilities are streams. The control reader has its
-- own stream and never borrows the connection endpoint.
type Op = enum#u32 Open#0 | Prove#1 | Keep#2 | Discard#3 | Closed#4 | OpenService#5

type Grant = rec
  admission std.ap.Admission,
  account arr 16 byte,
  display buffer 254 byte,
  token arr 32 byte,
  scope arr 32 byte,
  services bool

type Reply = rec
  tx opt wchan arr byte,
  rx opt rchan arr byte,
  grant Grant,
  again bool,
  baseline bool,
  serial int

type Request = rec
  reply opt wchan Reply,
  op Op,
  version int,
  refused int,
  slot byte,
  account arr 16 byte,
  email buffer 254 byte

type State = rec
  connection opt std.quic.Connection,
  reader opt task int,
  slot byte,
  account arr 16 byte,
  services bool

type Route = rec
  out opt wchan Request,
  home opt wchan bool,
  interrupt opt wchan bool,
  candidate byte

global queue Route
global generation int

-- A definite denial stops unattended retries for this account. An
-- explicit operation can try again and wake discovery on success.
global refused int

-- A required feature cannot change on retry with this client. Keep the
-- saved identity for offline use and retry on account change or reboot.
global incompatible bool

-- Home reads the current account status on wake or rebind. Its worker
-- may itself be waiting for the connection owner, so never wait here.
fn notifyhome route ref Route = {
  if let tx = route.home then {
    select {
      send tx true _ => { }
      default => { }
    }
    route.home = Some tx
  }
}

fn sender route ref Route -> opt wchan Request = {
  if let out = route.out then {
    let copyout = clone out
    route.out = Some out
    return Some copyout
  }
  None
}

fn ask request Request -> Reply = {
  if let out = sender queue then {
    let back, result = channel Reply 1
    var req = request
    req.reply = Some back
    if send out req then if let answer = recv result then return answer
  }
  Reply { }
}

fn request op Op, slot byte, email str -> Reply = {
  var req = Request { op = op, slot = slot, version = epoch, refused = refused }
  for b in email { push req.email b }
  ask req
}

-- Dropping a topic can precede the peer's stream-credit update. Retry
-- zero-effect OPEN outside the owner so another stream can report loss.
-- On failure return a generation only for a sustained lack of credit.
fn borrow -> opt std.quic.Stream, int = take Open

-- The relay on this connection did not enable named services.
const BASELINE int = -2

fn take op Op -> opt std.quic.Stream, int = {
  let version = epoch
  if !account.settled account.attempts || epoch != version then return None, -1
  let slot = active.slot
  let deadline = monotime () + 10sec
  while epoch == version {
    var result = request op slot ""
    if result.baseline then return None, BASELINE
    if let tx = result.tx then if let rx = result.rx then return Some std.quic.Stream { tx, rx }, result.serial
    if !result.again then break
    if monotime () >= deadline then return None, result.serial
    std.time.sleep 10ms
  }
  None, -1
}

fn openstream -> opt std.quic.Stream = {
  let opened, _ = borrow ()
  opened
}

-- A stalled topic and the control reader can report the same loss.
-- Only the owner retires the connection, and only that generation.
fn closed serial int = {
  if serial == generation then if let out = sender queue then {
    let _ = send out Request { op = Closed, version = serial }
  }
}

-- The owner drops the old admission before handling the account fence.
fn interruptproof route ref Route = {
  if let wake = route.interrupt then {
    select {
      send wake false _ => { }
      default => { }
    }
  }
}

fn keep slot byte, account arr 16 byte = {
  interruptproof queue
  let _ = ask { op = Keep, slot = slot, account = account }
}

fn discard slot byte = {
  if queue.candidate == slot then interruptproof queue
  let _ = request Discard slot ""
}

fn stop state ref State = {
  generation = generation + 1
  state.reader = None
  if let opened = state.connection then {
    var c = opened
    std.quic.closewitherror c 0
  }
  state.slot = 0
  state.account = arr 16 byte
  state.services = false
}

-- Only TOKEN appears after admission. The server closes the whole
-- connection on revocation. Ignore a reply from an abandoned session.
fn watch stream std.quic.Stream, initial std.ap.Reader, serial int, slot byte, id arr 16 byte -> int = {
  var s = stream
  var r = initial
  while serial == generation {
    use std.ap
    if r.begin == r.end then {
      let status, size = std.quic.readinto s true r.pending
      if serial != generation then return 0
      if status == std.quic.Again then continue
      if status != std.quic.Ok then break
      r.begin = 0
      r.end = size
    }
    r.deadline = monotime () + 10sec
    let n, op = ap.prefix r s
    if n != 33 || op != ap.TOKEN then break
    var token = arr 32 byte
    if !ap.take r s token || serial != generation then break
    if active.enrolled && slot == active.slot && ap.equal id active.account then active.token = token
  }
  closed serial
  0
}

fn authenticate p ref Profile, v ref std.vault.Link, r ref std.ap.Reader, s ref std.quic.Stream, version int -> Grant = {
  use std.ap
  var state = ap.Session { }
  if !ap.equal p.token (arr 32 byte) then {
    let n, op = ap.prefix r s
    if n == 1 && op == ap.DENIED then return Grant { admission = ap.Refused }
    let f = ap.control r s n op
    if f.len == 5 && op == ap.INCOMPATIBLE && !ap.equal f[1..5] (arr 4 byte) then return Grant { admission = ap.Incompatible }
    if f.len != 5 || op != ap.RESUMED || !ap.enabled f[1..5] state.services then return Grant { }
    return Grant { admission = ap.Admitted, account = p.account, token = p.token, scope = p.scope, display = p.display, services = state.services }
  }
  let admission, nonce = ap.emailchallenge r s p.email
  if admission != ap.Admitted then return Grant { admission = admission }
  if version != epoch then return Grant { }
  var proof = ap.AccountProof { }
  if !std.vault.accountproof v p.slot p.name[0..p.namesize] p.email nonce proof || version != epoch then return Grant { }
  if !writecurrent s proof.frame version r.deadline then return Grant { }
  let verified = ap.signedin r s state
  if verified != ap.Admitted then return Grant { admission = verified }
  if !ap.equal proof.account (arr 16 byte) && !ap.equal proof.account state.account then return Grant { admission = ap.Refused }
  if version != epoch then return Grant { }
  let scoped, scope = std.vault.derive v (std.account.keyname p.slot) state.token
  if !scoped then return Grant { }
  Grant { admission = ap.Admitted, account = state.account, display = state.display, token = state.token, scope = scope, services = state.services }
}

-- Proof and TLS frames need more data stacks than OPEN. Hold those
-- stacks only while establishing the connection, then hand stream 0 to
-- the control reader along with any bytes coalesced with admission.
type Verified = rec
  connection opt std.quic.Connection,
  control opt std.quic.Stream,
  reader std.ap.Reader,
  grant Grant

fn verify service std.quic.Service, keeper std.vault.Link, profile Profile, version int, candidate bool -> Verified = {
  var q = service
  var v = keeper
  var p = profile
  let opened, ready = openrelay p q
  if let conn = opened then if let stream = ready then {
    var s = stream
    var r = std.ap.Reader { deadline = monotime () + 10sec }
    if version != epoch then return Verified { }
    var answer = authenticate p v r s version
    if version != epoch then return Verified { }
    if answer.admission != std.ap.Admitted then return Verified { grant = answer }
    if !candidate && !std.ap.equal answer.account p.account then return Verified { }
    return Verified { connection = Some conn, control = Some s, reader = r, grant = answer }
  }
  Verified { }
}

fn verifying service std.quic.Service, keeper std.vault.Link, profile Profile, version int, candidate bool, ready wchan bool -> Verified = {
  let result = verify service keeper profile version candidate
  let _ = send ready true
  result
}

-- Discard may have started while the owner was closing the old connection.
fn dial state ref State, q ref std.quic.Service, v ref std.vault.Link, p ref Profile, version int, candidate bool -> Grant = {
  if epoch != version || candidate && account.claims[int p.slot - 1] != account.Held then return Grant { }
  let notify, done = channel bool 1
  queue.candidate = if candidate then p.slot else byte 0
  queue.interrupt = Some (clone notify)
  let proof = spawn coro verifying std.quic.Service { clone q.out } (std.vault.share v) (copy p) version candidate notify
  let finished = if let ready = recv done then ready else false
  queue.interrupt = None
  queue.candidate = 0
  if !finished || epoch != version then return Grant { }
  if let result = await proof then {
    var checked = result
    if epoch != version then return Grant { }
    if let c = checked.connection then if let s = checked.control then {
      state.slot = p.slot
      state.account = checked.grant.account
      state.services = checked.grant.services
      state.connection = Some c
      state.reader = Some (spawn coro watch s checked.reader generation p.slot checked.grant.account)
    }
    return checked.grant
  }
  Grant { }
}

-- An Open queued behind the first denial shares that result. A fresh
-- explicit request after the denial can make another attempt.
fn handle state ref State, q ref std.quic.Service, v ref std.vault.Link, req ref Request -> Reply = {
  use std.ap
  if req.op == Keep || req.op == Discard || req.op == Closed then {
    if req.op == Keep && (req.slot == 0 || req.slot != state.slot || !ap.equal req.account state.account) || req.op == Discard && state.slot == req.slot || req.op == Closed && generation == req.version then stop state
    return Reply { }
  }
  if epoch != req.version || store.changing != 0 then return Reply { }
  var p = active
  if req.op == Prove then {
    if p.casize == 0 || req.slot < 1 || req.slot > 2 || account.claims[int req.slot - 1] != account.Held then return Reply { }
    stop state
    p.slot = req.slot
    p.email = req.email
    p.token = arr 32 byte
    p.scope = arr 32 byte
    return Reply { grant = dial state q v p req.version true }
  }
  if !serving || !p.enrolled || p.slot != req.slot || incompatible then return Reply { }
  if state.slot != 0 && (state.slot != p.slot || !ap.equal state.account p.account) then return Reply { }
  if refused == epoch && req.refused != refused then return Reply { }
  if state.slot == 0 then {
    var answer = dial state q v p req.version false
    if epoch != req.version then return Reply { }
    if answer.admission == ap.Refused && !ap.equal p.token (arr 32 byte) then {
      p.token = arr 32 byte
      active.token = arr 32 byte
      answer = dial state q v p req.version false
    }
    if epoch != req.version then return Reply { }
    if answer.admission == ap.Incompatible then {
      incompatible = true
      print "Garden AP requires an updated Garden.\n"
      notifyhome queue
    }
    if answer.admission == ap.Refused then refused = epoch
    if answer.admission != ap.Admitted then return Reply { }
    if refused == epoch then {
      refused = 0
      instances.wake instances.changed
    }
    active.token = answer.token
    active.scope = answer.scope
  }
  if req.op == OpenService && !state.services then return Reply { baseline = true }
  if let conn = state.connection then {
    use std.quic
    var c = conn
    let status, opened = quic.open c
    state.connection = Some c
    if status == quic.Lost || status == quic.Invalid then stop state
    if status == quic.Again then return Reply { again = true, serial = generation }
    if epoch == req.version && status == quic.Ok then if let stream = opened then {
      var s = stream
      return Reply { tx = Some (clone s.out), rx = Some (clone s.inbox), serial = generation }
    }
  }
  Reply { }
}

fn run service std.quic.Service, keeper std.vault.Link, input rchan Request -> int = {
  var q = service
  var v = keeper
  var state = State { }
  for value in input {
    var req = value
    let result = handle state q v req
    if let back = req.reply then { let _ = send back result }
  }
  0
}

fn start q ref std.quic.Service, v ref std.vault.Link -> task int = {
  let out, input = channel Request
  queue.out = Some out
  spawn coro run std.quic.Service { clone q.out } (std.vault.share v) input
}

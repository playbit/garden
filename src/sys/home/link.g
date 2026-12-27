-- The projects a person shares, on the one port to another Garden. A cell of
-- its own holds the port, so a busy window never holds up a save. It starts
-- another cell with a transport for each project. That sends on the port
-- itself, behind the project's mark (sys.fs.transport), and this cell sorts
-- what arrives.
--
-- Whoever links the two Gardens decides which one is at the other end, and
-- can link another one later. A Garden there is told the names of the shared
-- projects, and can have each of them whole.
type Offer = rec filesystem arr 16 byte, name buffer 64 byte

type Offers = arr projects.LIMIT Offer

-- Home shares a project, or stops. volume takes a transport's channels.
type Lane = rec offer Offer, on bool, volume opt wchan fs.peer.Ends

type Start = rec port std.gateway.Peer, lanes rchan Lane, heard wchan Offers

-- What this Garden offers, and the way to each project's transport.
type Open = rec
  offer Offer,
  tx opt wchan arr byte,
  running opt task int,
  turn int

global open arr projects.LIMIT Open

-- Between the two Homes a mark of zeros comes first, then ASK or LIST, then
-- the sender's Offers in nibbles. ASK is answered with LIST, also by a Garden
-- that shares nothing, so each end learns that somebody is there.
const ASK byte = 1

const LIST byte = 2

-- Whose bytes come now, by the mark before them.
const NOBODY int = -1

const HOME int = -2

global whose int
global digits int
global mark arr 16 byte
global note buffer byte

-- Whether the other Garden has answered since this cell started.
global met bool

fn run boot Start = {
  var start = Start { std.gateway.Peer { clone boot.port.out, clone boot.port.inbox }, clone boot.lanes, clone boot.heard }
  whose = NOBODY
  digits = 32
  var wait = 1sec
  var next = monotime ()
  loop {
    var due = Some next
    if met then due = None
    select {
      recv start.port.inbox message => if let bytes = message then sort bytes (ref start) else return
      recv start.lanes message => if let lane = message then {
        var l = lane
        change (ref l) (ref start)
      } else return
      until due => {
        tell (ref start) ASK
        next = monotime () + wait
        if wait < 1hour then wait = 2 * wait
      }
    }
  }
}

fn tell s ref Start, kind byte = {
  var packet = buffer 4000 byte
  for b in fs.transport.mark (arr 16 byte) { push packet b }
  push packet kind
  var offers = arr projects.LIMIT Offer
  for i in 0..offers.len { offers[i] = open[i].offer }
  for b in encode offers {
    push packet (b >> 4)
    push packet (b & 15)
  }
  let _ = send s.port.out (copy packet[0..packet.len])
}

-- A message can end anywhere, and a cut can drop any part of one.
fn sort bytes str, s ref Start = {
  var i = 0
  while i < bytes.len {
    if bytes[i] == fs.transport.LANE then {
      digits = 0
      whose = NOBODY
      trim note
      i = i + 1
    } else if digits < 32 then {
      if bytes[i] > 15 then digits = 32 else {
        mark[digits / 2] = mark[digits / 2] << 4 | bytes[i]
        digits = digits + 1
        if digits == 32 then {
          whose = lane mark
          if whose == NOBODY then tell s ASK
        }
      }
      i = i + 1
    } else {
      var end = i
      while end < bytes.len && bytes[end] != fs.transport.LANE { end = end + 1 }
      if whose == HOME then read bytes[i..end] s else if whose >= 0 then deliver whose bytes[i..end]
      i = end
    }
  }
}

fn lane id arr 16 byte -> int = {
  if std.ap.equal id (arr 16 byte) then return HOME
  for i in 0..open.len { if std.ap.equal open[i].offer.filesystem id then return i }
  NOBODY
}

-- A project whose cell takes nothing for a while also holds up the others.
fn deliver i int, bytes str = {
  let o = ref open[i]
  let held = o.tx
  if let tx = held then {
    o.tx = Some (clone tx)
    let _ = send tx (copy bytes)
  }
}

fn read bytes str, s ref Start = {
  let size = 1 + 2 * (encode (arr projects.LIMIT Offer)).len
  for b in bytes { if note.len < size then push note b }
  if note.len < size || note[0] != ASK && note[0] != LIST then return
  if note[0] == ASK then tell s LIST
  var packed = buffer byte
  for k in 0..note.len / 2 { push packed (note[1 + 2 * k] << 4 | note[2 + 2 * k]) }
  trim note
  if let named = decode Offers packed then {
    met = true
    let _ = send s.heard named
  }
}

fn change lane ref Lane, s ref Start = {
  var i = -1
  for k in 0..open.len {
    if std.ap.equal open[k].offer.filesystem lane.offer.filesystem then i = k
    if i < 0 && std.ap.equal open[k].offer.filesystem (arr 16 byte) then i = k
  }
  if i < 0 then return
  open[i].turn = open[i].turn + 1
  open[i].running = None
  open[i].offer = if lane.on then lane.offer else Offer { }
  if whose == i then whose = NOBODY
  let given = lane.volume
  if lane.on then if let volume = given then open[i].running = Some (spawn coro tend i open[i].turn volume (clone s.port.out))
  tell s LIST
}

-- One project's transport, between the port and the project's own cell.
type Wire = rec port fs.transport.Link, project fs.transport.Link, mark buffer fs.transport.MARK byte

fn transport w Wire = fs.transport.run fs.transport.Link { clone w.port.tx, clone w.port.rx } fs.transport.Link { clone w.project.tx, clone w.project.rx } w.mark

-- A transport ends when its project's cell or it fails. Try another while
-- the project is there. Dropping this task ends its transport, but not a
-- coroutine that sleeps, so every wait is followed by a look at turn. Its
-- tx stays until the next one, since a transport that loses it complains.
fn tend i int, turn int, volume wchan fs.peer.Ends, out wchan arr byte -> int = {
  while open[i].turn == turn {
    let tx, inbox = channel arr byte 16
    let asks, asked = channel arr byte 4
    let answers, answered = channel arr byte 4
    if !send volume fs.peer.Ends { asked, answers } || open[i].turn != turn then return 0
    open[i].tx = Some tx
    let child = spawn cell transport Wire { fs.transport.Link { clone out, inbox }, fs.transport.Link { asks, answered }, fs.transport.mark open[i].offer.filesystem }
    if let running = child then { let _ = await running }
    if open[i].turn != turn then return 0
    open[i].tx = None
    let again = monotime () + 1sec
    select { until again => { } }
  }
  0
}

-- ---- In Home ----

global lanes opt wchan Lane
global heard opt rchan Offers
global cell opt cell

-- Whether that cell runs.
global linked bool

-- What the Garden at the other end shares. None until it has answered.
global offers opt Offers

fn start port std.gateway.Peer = {
  let tx, orders = channel Lane 16
  let told, rx = channel Offers 1
  let tell, link = channel Start 1
  let _, none = channel projects.Start 1
  let _ = send tell Start { port, orders, told }
  if let child = spawn prog projects.main projects.Job { none, link } then {
    cell = Some child
    linked = true
    lanes = Some tx
    heard = Some rx
  }
}

-- With no port nothing is carried, so a project can always be stopped.
fn put lane Lane -> bool = {
  if !linked then return !lane.on
  select {
    send lanes lane ok => ok
    default => false
  }
}

fn take message opt Offers = {
  offers = message
  std.ui.again ()
  if let _ = message then return
  linked = false
  heard = None
  lanes = None
}

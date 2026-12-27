-- A project's catalogue is an ordinary folder with a file for each branch.
-- The file's ID is the branch, its name is the branch's name and its body
-- is the revision that the branch shows now (docs/file_system.md, Branches
-- of a project). Home lists it to know the branches, and saves, moves and
-- deletes those files to start, rename and close them.
--
-- A cell of its own does that, so a project that is slow to answer never
-- holds up a window. It takes a session for each order and gives it back,
-- since a project has only ten and every open window uses some.
type OrderKind = enum#u32 List#0 | Fork#1 | Rename#2 | Close#3 | Find#4 | Ended#5

-- branch, or revision when that is not zero, is what the order is about.
-- seen is the revision a branch showed the person who starts another from it.
type Order = rec
  kind OrderKind,
  branch int,
  revision std.fs.Digest,
  seen std.fs.Digest,
  name buffer 64 byte,
  request std.fs.RequestId

-- One branch, or the end of an order when branch is 0. status is what came
-- of the order and listed whether every branch followed. made is the branch
-- that a Fork started or a Close ended. merged says that Main has every save from here.
-- reviews is the branch whose work a review's result takes in, and name is
-- then the review's.
type Event = rec
  project int,
  kind OrderKind,
  branch int,
  name buffer 64 byte,
  filesystem arr 16 byte,
  revision std.fs.Digest,
  apart bool,
  merged bool,
  reviews int,
  status std.fs.Status,
  listed bool,
  made int

type Start = rec
  project int,
  root std.fs.Root,
  orders rchan Order,
  events wchan Event

fn main start Start = {
  var root = std.fs.Root { clone start.root.tx }
  for order in start.orders {
    let status, made = perform (ref root) order
    let listed = order.kind != Find && list (ref root) start.project (clone start.events) == std.fs.Ok
    if !send start.events Event { project = start.project, kind = order.kind, revision = order.revision, status = (if order.kind == List && !listed then std.fs.Offline else status), listed = listed, made = made } then return
  }
}

fn perform root ref std.fs.Root, order Order -> std.fs.Status, int = {
  use std.fs
  if order.kind == List then return fs.Ok, 0
  if order.kind == Find then {
    let found, _ = fs.exact root order.revision
    return found, 0
  }
  let status, grant = fs.session root
  if status != fs.Ok then return (if status == fs.Full then fs.Busy else status), 0
  var s = try grant
  if order.kind == Fork then {
    let read, bytes = body root (ref s) order
    if read != fs.Ok then return read, 0
    let f = fs.open (ref s) order.name (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    if f.status != fs.Ok then return f.status, 0
    let wrote, _ = fs.write (ref s) f.file 0 bytes
    let done = fs.close (ref s) f.file (if wrote == fs.Ok then fs.SYNC else fs.DISCARD) order.request
    return (if wrote == fs.Ok then done.status else wrote), done.info.file
  }
  let f = fs.lookup (ref s) order.branch
  if f.status != fs.Ok then return f.status, 0
  if order.kind == Close then return (fs.delete (ref s) f.file order.request).status, order.branch
  let folder = fs.lookup (ref s) 1
  if folder.status != fs.Ok then return folder.status, 0
  (fs.move (ref s) f folder order.name fs.EXCLUSIVE order.request).status, 0
}

-- The bytes that name what a version shows. Conflict means that a branch
-- shows something else than the person saw, or saves that need joining
-- first, and End that the project gave a revision's contents back.
fn body root ref std.fs.Root, s ref std.fs.Session, order Order -> std.fs.Status, std.fs.Revision = {
  use std.fs std.ap
  if ap.equal order.revision (arr 32 byte) then {
    let status, bytes = fs.selected s order.branch
    let same = status == fs.Ok && ap.equal (sha256 bytes) order.seen
    return (if status == fs.Full || status == fs.Ok && !same then fs.Conflict else status), bytes
  }
  let status, view = fs.exact root order.revision
  if status != fs.Ok then return (if status == fs.Missing then fs.End else status), buffer 80 byte
  var origin = try view
  let read, bytes = fs.revision (ref origin)
  read, bytes
}

const MAGIC str = "GRDNREV2"

type Found = rec e Event, bytes std.fs.Revision

-- One more than Home takes, which tells it that a list was cut.
global listing buffer 65 Found

-- What the last list compared. The answer for two revisions never changes.
type Compared = rec main std.fs.Digest, revision std.fs.Digest, merged bool

global compared buffer 65 Compared

-- A folder or a note may lie beside the branches. The reviews' results are
-- branches in a folder of their own. A branch without a save names none, so
-- its body is the magic alone.
fn list root ref std.fs.Root, project int, events wchan Event -> std.fs.Status = {
  use std.fs
  let status, grant = fs.readonly root 1
  if status != fs.Ok then return status
  var s = try grant
  trim listing
  for pass in 0..2 {
    var parent = fs.any ()
    if pass == 1 then {
      let folder = fs.open (ref s) "reviews" fs.READ (fs.any ())
      if folder.status == fs.Missing then break
      if folder.status != fs.Ok then return folder.status
      parent = folder.file
    }
    let it = fs.list (ref s) parent
    if it.status != fs.Ok then return it.status
    loop {
      let row = fs.next (ref s) it.file
      if row.status == fs.End then break
      if row.status != fs.Ok then return row.status
      let name = look.words row.data[0..look.fit row.data[0..row.count] 64]
      let read = if pass == 0 then branch (ref s) project row.file row.info name 0 else result (ref s) project row.file name
      if read != fs.Ok then return read
      let closed = fs.close (ref s) row.file 0 { }
      if closed.status != fs.Ok then return closed.status
    }
  }
  var main = 0
  for i in 0..listing.len { if listing[i].e.branch == fs.MAIN then main = i }
  var next = buffer 65 Compared
  for i in 0..listing.len {
    var e = listing[i].e
    let c = Compared { listing[main].e.revision, e.revision, false }
    let known = before c
    e.merged = if known >= 0 then compared[known].merged else has (ref s) listing[main].bytes listing[i].bytes
    push next Compared { c.main, c.revision, e.merged }
    if !send events e then return fs.Offline
  }
  compared = next
  fs.Ok
}

fn before c Compared -> int = {
  for i in 0..compared.len {
    if std.ap.equal compared[i].main c.main && std.ap.equal compared[i].revision c.revision then return i
  }
  -1
}

fn has s ref std.fs.Session, main str, bytes str -> bool = {
  let status, both = std.fs.common s main bytes
  status == std.fs.Ok && std.ap.equal both bytes
}

-- Two devices that saved apart leave two saves, or two assignments. Full
-- means more than one revision can join, and says nothing about the others.
-- A list that is cut keeps Main.
fn branch s ref std.fs.Session, project int, file std.fs.Token, info std.fs.FileInfo, name str, reviews int -> std.fs.Status = {
  use std.fs
  if listing.len == 65 && info.file != fs.MAIN || !fs.hasblob info then return fs.Ok
  var head = arr 80 byte
  let read, n = fs.read s file 0 head
  if read != fs.Ok || n < 8 || !std.ap.equal head[0..8] MAGIC then return fs.Ok
  let more, _ = fs.head s file 1
  var f = Found { e = Event { project = project, branch = info.file, filesystem = info.filesystem, reviews = reviews, apart = n > 32 } }
  if more == fs.Ok then {
    let all, bytes = fs.selected s info.file
    if all != fs.Ok && all != fs.Full then return all
    f.bytes = bytes
    f.e.apart = all == fs.Full || bytes.len > 32
  }
  if f.bytes.len == 0 then for b in head[0..n] { push f.bytes b }
  f.e.revision = sha256 f.bytes
  for b in name { push f.e.name b }
  if listing.len < 65 then push listing f else listing[64] = f
  fs.Ok
}

-- A review's folder is named by the branch it takes work from (review.name).
fn result s ref std.fs.Session, project int, folder std.fs.Token, name str -> std.fs.Status = {
  use std.fs
  let source = review.source name
  if source == 0 then return fs.Ok
  let f = fs.openat s folder "candidate" fs.READ (fs.any ())
  if f.status == fs.Missing then return fs.Ok
  if f.status != fs.Ok then return f.status
  let read = branch s project f.file f.info name source
  let closed = fs.close s f.file 0 { }
  if read != fs.Ok then read else closed.status
}

-- ---- In Home ----

-- A project Home was given. open counts its branches, 0 before the first
-- list. ticket names the prompt that waits for the order under way. stale
-- says that the last look failed, and partial that Home has no room for
-- every branch.
type Project = rec
  name buffer 64 byte,
  filesystem arr 16 byte,
  root opt std.fs.Root,
  orders opt wchan Order,
  running opt task int,
  looking bool,
  acting bool,
  looked MonoTime,
  open int,
  window int,
  ticket int,
  staged buffer 64 Event,
  more bool,
  stale bool,
  partial bool

const LIMIT int = 4

-- A counted buffer cannot hold channels, so count says how many there are.
global all arr LIMIT Project

global count int
global events opt rchan Event

type Feed = rec tx opt wchan Event

global feed Feed

-- The caller decides which projects a person has. Home keeps the root and
-- gives every program a session on one file of one branch.
fn supply name str, root std.fs.Root -> bool = {
  if count == LIMIT then return false
  if count == 0 then {
    let tx, rx = channel Event 1
    feed.tx = Some tx
    events = Some rx
  }
  var p = Project { root = Some root }
  data.add (ref p.name) name
  all[count] = p
  count = count + 1
  start (count - 1)
  true
}

fn start i int = {
  let ask, orders = channel Order 1
  let f = ref feed
  let held = f.tx
  if let tx = held then {
    f.tx = Some (clone tx)
    if let root = lend i then {
      all[i].running = Some (spawn coro watch i root orders tx)
      all[i].orders = Some ask
    }
  }
  let _ = order i { } 0 0
}

-- The channels outlive the cell, so say when it is gone. The project
-- keeps this task, as dropping it ends the cell.
fn watch i int, root std.fs.Root, orders rchan Order, events wchan Event -> int = {
  let child = spawn prog main Start { i, root, orders, clone events }
  if let running = child then { let _ = await running }
  if send events Event { project = i, kind = Ended } then 1 else 0
}

-- The cell ended. What it was asked may have been done or not.
fn ended i int = {
  let p = ref all[i]
  p.running = None
  p.orders = None
  trim p.staged
  p.more = false
  p.looking = false
  if p.acting then answered i std.fs.Offline 0
  p.acting = false
  p.looked = monotime ()
  due = Some (p.looked + AGAIN * 1sec)
  std.ui.again ()
}

-- Ask again whoever has not listed a branch yet, or whose cell ended.
fn advance = {
  due = None
  for i in 0..count {
    let lost = if all[i].orders then false else true
    if !lost && all[i].open > 0 || all[i].looking then continue
    if monotime () < all[i].looked + AGAIN * 1sec then {
      due = Some (all[i].looked + AGAIN * 1sec)
      continue
    }
    if lost then start i else { let _ = order i { } 0 0 }
  }
  std.ui.again ()
}

fn waiting = {
  for i in 0..count {
    if all[i].partial then {
      var text = buffer 128 byte
      data.add128 (ref text) all[i].name
      data.add128 (ref text) " has more branches than Home can show."
      std.ui.para text look.colors.quiet
    }
    if all[i].open > 0 then continue
    var text = buffer 128 byte
    data.add128 (ref text) all[i].name
    data.add128 (ref text) " has not answered yet. Home keeps asking."
    std.ui.para text look.colors.quiet
  }
}

-- An action waits behind a look that is under way, and nothing else.
fn order i int, o Order, window int, ticket int -> bool = {
  let p = ref all[i]
  if p.acting || o.kind == List && p.looking then return false
  select {
    send p.orders o ok => if !ok then return false
    default => return false
  }
  if o.kind == List then p.looking = true else {
    p.acting = true
    p.window = window
    p.ticket = ticket
  }
  p.looked = monotime ()
  true
}

fn find filesystem arr 16 byte -> int = {
  for i in 0..count { if std.ap.equal all[i].filesystem filesystem then return i }
  -1
}

fn heard filesystem arr 16 byte -> bool = {
  let i = find filesystem
  i >= 0 && all[i].open > 0
}

-- A wait covers one file and there is none for a folder, so look again
-- while a page of the project is on screen.
const AGAIN int = 2

-- When a page wants to be drawn again to look.
global due opt MonoTime

fn shown v int = {
  let i = if v == views.PERSONAL then -1 else find (views.filesystem v)
  if i < 0 then return
  if all[i].stale && all[i].open > 0 then std.ui.box { w = std.ui.FILL, padx = 20, pady = 8 } {
    std.ui.para "Home could not look for newer saves and keeps trying. Closing a window of this project can help." look.colors.quiet
  }
  let p = ref all[i]
  let next = p.looked + AGAIN * 1sec
  if !p.looking && monotime () >= next then { let _ = order i { } 0 0 }
  due = Some (monotime () + AGAIN * 1sec)
}

fn take event opt Event = {
  let e = if let value = event then value else {
    events = None
    return
  }
  let p = ref all[e.project]
  if e.kind == Ended then return ended e.project
  if e.branch != 0 then {
    if p.staged.len < 64 then push p.staged e else {
      if e.branch == std.fs.MAIN then p.staged[63] = e
      p.more = true
    }
    return
  }
  if e.kind == List then p.looking = false else p.acting = false
  if e.kind == Find then return found e
  p.stale = !e.listed
  if e.listed then arrived e.project
  if e.kind == Close && e.status == std.fs.Ok then gone (views.find { filesystem = p.filesystem, branch = e.made })
  trim p.staged
  p.more = false
  if p.open == 0 then due = Some (monotime () + AGAIN * 1sec)
  if e.kind != List then answered e.project e.status e.made
}

-- A list that did not fit does not say which branches closed.
fn arrived i int = {
  let p = ref all[i]
  p.open = p.staged.len
  p.partial = p.more
  for e in p.staged { arrive i e }
  if p.more then return
  for v in views.PERSONAL + 1..views.all.len {
    let s = views.all[v].selector
    if views.exact v || !std.ap.equal s.filesystem p.filesystem then continue
    var open = false
    for e in p.staged { if e.branch == s.branch then open = true }
    if !open then gone v
  }
}

-- The result of a finished review only gets a row if it had one.
fn arrive i int, e Event = {
  let p = ref all[i]
  p.filesystem = e.filesystem
  let s = views.Selector { filesystem = e.filesystem, branch = e.branch }
  var v = views.find s
  var name = e.name
  if e.reviews != 0 then {
    if v < 0 && e.merged then return
    let source = views.find { filesystem = e.filesystem, branch = e.reviews }
    if source < 0 then return
    v = review.admit source e.name e.branch
    name = review.called source v e.name
  } else if v < 0 || !views.granted v then if let root = lend i then v = views.admit s p.name e.name root
  if v < 0 then {
    p.partial = true
    return
  }
  views.saved v name e.revision e.apart
  views.all[v].merged = e.merged
}

fn gone v int = {
  if v < 0 || views.all[v].closed then return
  views.withdraw v
  views.all[v].closed = true
}

fn lend i int -> opt std.fs.Root = {
  let p = ref all[i]
  let held = p.root
  if let root = held then {
    p.root = Some std.fs.Root { clone root.tx }
    return Some root
  }
  None
}

-- ---- What a person asks for on a branch's page ----

fn busy v int -> bool = {
  let i = find (views.filesystem v)
  i < 0 || all[i].acting
}

fn warning action files.Action, v int -> str = match action {
  files.NewBranch => if unsaved v then "It starts from the last save. Text not saved yet stays in its window." else "It starts from exactly what this version shows."
  files.CloseBranch => "Its saves stay in the project's history and its conversation can still be read. Windows open on it can no longer save."
  _ => "Links to it and its conversation keep working."
}

-- An editor may hold text that no save has. Home cannot see into it.
fn unsaved v int -> bool = {
  for i in 0..files.VIEWS {
    if launch.windows[i].scene != 0 && launch.windows[i].file.view == v && v != views.PERSONAL then return true
    if files.sheets[i].view == v && files.sheets[i].unsaved then return true
  }
  false
}

-- Each order from a prompt has a ticket, so that its answer finds that
-- prompt and no later one.
global tickets int

fn asks pane ref files.Browser, i int, o Order = {
  if !order i o pane.window (tickets + 1) then return tell pane (refusal std.fs.Busy)
  tickets = tickets + 1
  pane.ticket = tickets
  tell pane "Waiting for the project..."
}

-- A second press while the answer is on its way asks nothing more.
fn waits pane ref files.Browser, i int -> bool = all[i].acting && pane.ticket != 0 && pane.ticket == all[i].ticket

fn tell pane ref files.Browser, text str = {
  trim pane.note
  data.add128 (ref pane.note) text
  std.ui.again ()
}

-- A name is one part. With a slash the branch would land inside another.
fn submit pane ref files.Browser, action files.Action = {
  let v = (views.node pane.place.id).view
  let i = find (views.filesystem v)
  if i < 0 || waits pane i then return
  let s = views.all[v].selector
  let kind = if action == files.NewBranch then Fork else if action == files.RenameBranch then Rename else Close
  var o = Order { kind = kind, branch = s.branch, revision = s.revision, seen = views.all[v].revision, request = std.session.request () }
  let text = pane.input[0..pane.field.len]
  var valid = text.len > 0 && text.len <= 64
  for b in text { if b == 47 || b < 32 then valid = false }
  if kind != Close && !valid then return tell pane (refusal std.fs.Invalid)
  if kind == Fork && views.full () then return tell pane "Home shows as many versions as it can. No branch was made."
  data.add (ref o.name) text
  asks pane i o
}

fn refusal status std.fs.Status -> str = {
  use std.fs
  match status {
    fs.Occupied => "That name is already taken."
    fs.Invalid => "Use one name of at most 64 bytes, without a slash."
    fs.Missing => "This branch was closed meanwhile."
    fs.Busy => "This project is busy. Try again, or close one of its windows first."
    fs.Conflict => "Somebody saved here since. Look at what is here now, then try again."
    fs.End => "The project no longer has the contents of this revision."
    fs.Full => "This project has no room for that."
    fs.Denied => "No permission to change this project."
    _ => "The project did not answer. Look whether the change is there before trying again."
  }
}

-- Home stays where it is while a prompt is open.
fn answered i int, status std.fs.Status, made int = {
  let p = ref all[i]
  let pane = files.bywindow p.window
  std.ui.again ()
  if pane.ticket != p.ticket || pane.editing == files.Browse then return
  if status != std.fs.Ok then return tell pane (refusal status)
  let v = if pane.editing != files.NewBranch then 0 else views.find { filesystem = p.filesystem, branch = made }
  if v < 0 then return tell pane "The branch was made. Home will show it when it can."
  pane.editing = files.Browse
  if frame.front () == p.window then std.ui.letgo ()
  if v > 0 then files.reveal pane (views.top v)
}

const NOTHING str = "This link leads to nothing you can open. The branch may be closed, or you may not have access."

-- A link to a revision needs no branch that still shows it. Ask the
-- project first, so that a link to nothing leaves no row behind.
fn seek pane ref files.Browser, s views.Selector = {
  let i = find s.filesystem
  if i < 0 then return tell pane NOTHING
  if !waits pane i then asks pane i { kind = Find, revision = s.revision }
}

-- The row for one revision, made when Home has not shown it yet.
fn reveal i int, revision std.fs.Digest -> int = {
  let s = views.Selector { filesystem = all[i].filesystem, revision = revision }
  let v = views.find s
  if v >= 0 && views.granted v then return v
  let short = std.base58.encode revision
  var name = look.words "Revision "
  data.add (ref name) short[0..6]
  let root = if let r = lend i then r else return -1
  views.admit s all[i].name name root
}

-- The person may have cancelled or typed another link meanwhile.
fn found e Event = {
  let p = ref all[e.project]
  let pane = files.bywindow p.window
  std.ui.again ()
  let s = views.Selector { filesystem = p.filesystem, revision = e.revision }
  if pane.ticket != p.ticket || pane.editing != files.OpenLink then return
  if !links.names pane s then return trim pane.note
  if e.status == std.fs.Missing then return tell pane NOTHING
  if e.status != std.fs.Ok then return tell pane "The project did not answer. Try the link again."
  if reveal e.project s.revision < 0 then return tell pane "Home shows as many versions as it can. It can open this after a restart."
  if files.busy then return tell pane "Home is busy. Try again."
  files.ask pane files.OpenLink
}

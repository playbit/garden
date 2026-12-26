-- A project's catalogue is an ordinary folder with a file for each branch.
-- The file's ID is the branch, its name is the branch's name and its body
-- is the revision that the branch shows now (docs/file_system.md, Branches
-- of a project). Home lists it to know the branches, and saves, moves and
-- deletes those files to start, rename and close them.
--
-- A cell of its own does that, so a project that is slow to answer never
-- holds up a window. It takes a session for each order and gives it back,
-- since a project has only ten and every open window uses some.
type OrderKind = enum#u32 List#0 | Fork#1 | Rename#2 | Close#3

-- branch, or revision when that is not zero, is what the order is about.
type Order = rec
  kind OrderKind,
  branch int,
  revision std.fs.Digest,
  name buffer 64 byte,
  request std.fs.RequestId

-- One branch, or the end of an order when branch is 0. An order that did
-- not finish lists nothing. made is the branch that a Fork started.
type Event = rec
  project int,
  kind OrderKind,
  branch int,
  name buffer 64 byte,
  filesystem arr 16 byte,
  revision std.fs.Digest,
  apart bool,
  status std.fs.Status,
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
    let listed = if status == std.fs.Ok then list (ref root) start.project (clone start.events) else status
    if !send start.events Event { project = start.project, kind = order.kind, status = listed, made = made } then return
  }
}

fn perform root ref std.fs.Root, order Order -> std.fs.Status, int = {
  use std.fs
  if order.kind == List then return fs.Ok, 0
  let status, grant = fs.session root
  if status != fs.Ok then return status, 0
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
  if order.kind == Close then return (fs.delete (ref s) f.file order.request).status, 0
  let folder = fs.lookup (ref s) 1
  if folder.status != fs.Ok then return folder.status, 0
  (fs.move (ref s) f folder order.name fs.EXCLUSIVE order.request).status, 0
}

-- The bytes that name what a version shows now.
fn body root ref std.fs.Root, s ref std.fs.Session, order Order -> std.fs.Status, std.fs.Revision = {
  use std.fs
  if std.ap.equal order.revision (arr 32 byte) then {
    let status, bytes = fs.selected s order.branch
    return status, bytes
  }
  let status, view = fs.exact root order.revision
  if status != fs.Ok then return status, buffer 80 byte
  var origin = try view
  let read, bytes = fs.revision (ref origin)
  read, bytes
}

const MAGIC str = "GRDNREV2"

-- A folder or a note may lie beside the branches.
-- Two devices that saved apart leave two saves, or two assignments.
fn list root ref std.fs.Root, project int, events wchan Event -> std.fs.Status = {
  use std.fs
  let status, grant = fs.readonly root 1
  if status != fs.Ok then return status
  var s = try grant
  let it = fs.list (ref s) (fs.any ())
  if it.status != fs.Ok then return it.status
  loop {
    let row = fs.next (ref s) it.file
    if row.status == fs.End then return fs.Ok
    if row.status != fs.Ok then return row.status
    let info = row.info
    var head = arr 80 byte
    let read, n = if fs.hasblob info then fs.read (ref s) row.file 0 head else fs.End, 0
    if read == fs.Ok && n >= 32 && std.ap.equal head[0..8] MAGIC then {
      let more, _ = fs.head (ref s) row.file 1
      var e = Event { project = project, branch = info.file, filesystem = info.filesystem, apart = n > 32 || more == fs.Ok }
      std.blit e.revision info.descriptor[32..64]
      if more == fs.Ok then {
        let all, bytes = fs.selected (ref s) info.file
        if all != fs.Ok then return all
        e.revision = sha256 bytes
      }
      for b in row.data[0..look.fit row.data[0..row.count] 64] { push e.name b }
      if !send events e then return fs.Offline
    }
    let closed = fs.close (ref s) row.file 0 { }
    if closed.status != fs.Ok then return closed.status
  }
}

-- ---- In Home ----

-- A project Home was given. Its first branch is the one it began with,
-- which has the lowest ID whatever people call it.
type Project = rec
  name buffer 64 byte,
  filesystem arr 16 byte,
  root opt std.fs.Root,
  orders opt wchan Order,
  child opt cell,
  looking bool,
  acting bool,
  looked MonoTime,
  first int,
  window int

const LIMIT int = 4

-- A counted buffer cannot hold channels, so count says how many there are.
global all arr LIMIT Project

global count int
global events opt rchan Event

type Feed = rec tx opt wchan Event

global feed Feed
global staged buffer 64 Event

-- The caller decides which projects a person has. Home keeps the root and
-- gives every program a session on one file of one branch.
fn supply name str, root std.fs.Root -> bool = {
  if count == LIMIT then return false
  if count == 0 then {
    let tx, rx = channel Event 1
    feed.tx = Some tx
    events = Some rx
  }
  let ask, orders = channel Order 1
  var p = Project { orders = Some ask }
  data.add (ref p.name) name
  let f = ref feed
  let held = f.tx
  if let tx = held then {
    f.tx = Some (clone tx)
    p.child = spawn prog main Start { count, std.fs.Root { clone root.tx }, orders, tx }
  }
  p.root = Some root
  all[count] = p
  count = count + 1
  order (count - 1) { } 0
}

-- An action waits behind a look that is under way, and nothing else.
fn order i int, o Order, window int -> bool = {
  let p = ref all[i]
  if p.acting || o.kind == List && p.looking then return false
  select {
    send p.orders o ok => if !ok then return false
    default => return false
  }
  if o.kind == List then p.looking = true else {
    p.acting = true
    p.window = window
  }
  p.looked = monotime ()
  true
}

fn find filesystem arr 16 byte -> int = {
  for i in 0..all.len { if std.ap.equal all[i].filesystem filesystem then return i }
  -1
}

-- A wait covers one file and there is none for a folder, so look again
-- while a page of the project is on screen.
const AGAIN int = 2

-- When a page wants to be drawn again to look.
global due opt MonoTime

fn shown v int = {
  let i = if v == views.PERSONAL then -1 else find (views.filesystem v)
  if i < 0 then return
  let p = ref all[i]
  let next = p.looked + AGAIN * 1sec
  if !p.looking && monotime () >= next then { let _ = order i { } 0 }
  due = Some (monotime () + AGAIN * 1sec)
}

fn take event opt Event = {
  let e = if let value = event then value else {
    events = None
    return
  }
  if e.branch != 0 then {
    if staged.len < 64 then push staged e
    return
  }
  let p = ref all[e.project]
  if e.kind == List then p.looking = false else p.acting = false
  if e.status == std.fs.Ok then arrived e.project
  trim staged
  if e.kind != List then answered p.window e.status e.made p.filesystem
}

fn arrived i int = {
  let p = ref all[i]
  for e in staged {
    if p.first == 0 || e.branch < p.first then {
      p.first = e.branch
      p.filesystem = e.filesystem
    }
    let s = views.Selector { filesystem = e.filesystem, branch = e.branch }
    var v = views.find s
    if v < 0 || !views.granted v then if let root = lend i then v = views.admit s p.name e.name root
    if v >= 0 then views.saved v e.name e.revision e.apart
  }
  for v in views.PERSONAL + 1..views.all.len {
    let s = views.all[v].selector
    if views.exact v || !std.ap.equal s.filesystem p.filesystem then continue
    var open = false
    for e in staged { if e.branch == s.branch then open = true }
    if !open && views.granted v then {
      views.withdraw v
      views.all[v].closed = true
    }
  }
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

fn first v int -> bool = {
  let i = find (views.filesystem v)
  i >= 0 && all[i].first == views.all[v].selector.branch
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

fn submit pane ref files.Browser, action files.Action = {
  let v = (views.node pane.place.id).view
  let i = find (views.filesystem v)
  if i < 0 then return
  let s = views.all[v].selector
  let kind = if action == files.NewBranch then Fork else if action == files.RenameBranch then Rename else Close
  var o = Order { kind = kind, branch = s.branch, revision = s.revision, request = std.session.request () }
  let text = pane.input[0..pane.field.len]
  files.requester = pane.window
  files.status = std.fs.Ok
  if kind != Close && (text.len == 0 || text.len > 64) then files.status = std.fs.Invalid else {
    data.add (ref o.name) text
    if !order i o pane.window then files.status = std.fs.Busy
  }
  std.ui.again ()
}

fn answered window int, status std.fs.Status, made int, filesystem arr 16 byte = {
  let pane = files.bywindow window
  std.ui.again ()
  if pane.editing != files.NewBranch && pane.editing != files.RenameBranch && pane.editing != files.CloseBranch then return
  files.requester = window
  files.status = status
  if status != std.fs.Ok then return
  pane.editing = files.Browse
  if frame.front () == window then std.ui.letgo ()
  if made != 0 then {
    let v = views.find { filesystem = filesystem, branch = made }
    if v >= 0 then files.reveal pane (views.top v)
  }
}

-- A link to a revision needs no branch that still shows it. The project
-- answers whether it has that revision when the file is opened.
fn reach s views.Selector -> int = {
  let v = views.find s
  if v >= 0 || std.ap.equal s.revision (arr 32 byte) then return v
  let i = find s.filesystem
  if i < 0 then return -1
  let root = if let r = lend i then r else return -1
  let short = std.base58.encode s.revision
  var name = look.words "Revision "
  data.add (ref name) short[0..6]
  views.admit s all[i].name name root
}

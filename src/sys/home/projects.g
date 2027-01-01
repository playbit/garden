-- A project's catalogue is an ordinary folder with a file for each branch.
-- The file's ID is the branch, its name is the branch's name and its body
-- is the revision that the branch shows now (docs/file_system.md, Branches
-- of a project). Home lists it to know the branches, and saves, moves and
-- deletes those files to start, rename and close them.
--
-- A cell of its own does that, so a project that is slow to answer never
-- holds up a window. It takes a session for each order and gives it back,
-- since a project has only ten and every open window uses some.
type OrderKind = enum#u32 List#0 | Fork#1 | Rename#2 | Close#3 | Find#4 | Ended#5 | Begin#6 | Files#7 | Piece#8 | Versions#9 | Keep#10

-- branch, or revision when that is not zero, is what the order is about.
-- seen is the revision a branch showed the person who starts another from it.
-- ask and text are an agent's request about the branch's files (edit).
-- To keep one version of a file seen is that version's bytes, and expected
-- the file's revision with every version that the person saw. window asks for
-- a page's versions.
type Order = rec
  kind OrderKind,
  branch int,
  revision std.fs.Digest,
  seen std.fs.Digest,
  name buffer 64 byte,
  request std.fs.RequestId,
  ask std.gateway.ThreadFiles,
  text str,
  file int,
  expected std.fs.Token,
  window int

-- One branch, or the end of an order when branch is 0. status is what came
-- of the order and listed whether every branch followed. made is the branch
-- that a Fork started, a Close ended, or that a Fork could not start from
-- because its saves made apart cannot be joined, which crowded says of a
-- branch. merged says that Main has every
-- save from here. reviews is the branch whose work a review's result takes
-- in, and name is then the review's. After Files, made is how many entries
-- or bytes there were, or why not. A Piece has one entry's name or some of
-- a file's bytes as text, with its size and the file's token. answer has a
-- file's versions. late says that branch was closed, and that revision has
-- the saves that came to it afterwards. A str here would take one of the
-- cell's 64 data stacks for each Event that a task holds.
type Event = rec
  project int,
  kind OrderKind,
  branch int,
  name buffer 64 byte,
  filesystem arr 16 byte,
  revision std.fs.Digest,
  apart bool,
  crowded bool,
  merged bool,
  reviews int,
  status std.fs.Status,
  listed bool,
  made int,
  token std.fs.Token,
  size int,
  folder u32,
  text buffer std.gateway.THREAD_PIECE_MAX byte,
  file int,
  window int,
  answer apart.Answer,
  late bool

type Start = rec
  project int,
  fresh bool,
  root std.fs.Root,
  orders rchan Order,
  events wchan Event

-- A root holds sixteen programs (docs/store.md) and has no room for one more,
-- so the cell that links Gardens (sys.home.link) runs this one too. Each gives
-- it the one channel, with a message that is there before the cell starts.
type Job = rec project opt rchan Start, link opt rchan link.Start

fn main given Job = {
  var job = given
  if let start = job.link then { if let first = recv start then link.run first }
  if let start = job.project then { if let first = recv start then work first }
}

fn work start Start = {
  var root = std.fs.Root { clone start.root.tx }
  if start.fresh then if !send start.events Event { project = start.project, kind = Begin, status = first.write (ref root) } then return
  var exact = edit.Exact { }
  loop {
    let next = select {
      recv start.orders order => order
      until exact.left => {
        edit.leave (ref exact)
        continue
      }
    }
    let order = if let o = next then o else return
    if order.kind == Versions then {
      if !send start.events Event { project = start.project, kind = Versions, branch = order.branch, revision = order.revision, file = order.file, window = order.window, answer = apart.read (ref root) order } then return
      continue
    }
    if order.kind == Files then {
      let made = if order.ask.op >= u32 std.gateway.FilesBegin then seed.perform (ref root) order start.project (clone start.events) else edit.perform (ref root) (ref exact) order start.project (clone start.events)
      edit.release ()
      if !send start.events Event { project = start.project, kind = Files, made = made } then return
      continue
    }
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
    return crowded found, 0
  }
  if order.kind == Keep then return apart.keep root order, 0
  let status, grant = fs.session root
  if status != fs.Ok then return crowded status, 0
  var s = try grant
  if order.kind == Fork then {
    let read, bytes = body root (ref s) order
    if read != fs.Ok then return read, if read == fs.Full then order.branch else 0
    let f = fs.open (ref s) order.name (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    if f.status != fs.Ok then return f.status, 0
    let wrote, _ = fs.write (ref s) f.file 0 bytes
    let done = fs.close (ref s) f.file (if wrote == fs.Ok then fs.SYNC else fs.DISCARD) order.request
    let made = if wrote == fs.Ok then done.status else wrote
    return made, if made == fs.Ok then done.info.file else 0
  }
  let f = fs.lookup (ref s) order.branch
  if f.status != fs.Ok then return f.status, 0
  if order.kind == Close then return (fs.delete (ref s) f.file order.request).status, order.branch
  let folder = fs.lookup (ref s) 1
  if folder.status != fs.Ok then return folder.status, 0
  (fs.move (ref s) f folder order.name fs.EXCLUSIVE order.request).status, 0
}

-- Full means here that a project has no session left, not that its room is
-- used up.
fn crowded status std.fs.Status -> std.fs.Status = if status == std.fs.Full then std.fs.Busy else status

-- The bytes that name what a version shows. Conflict means that a branch
-- shows something else than the person saw, Full that no revision can join
-- the saves made apart there, and End that the project gave a revision's
-- contents back.
fn body root ref std.fs.Root, s ref std.fs.Session, order Order -> std.fs.Status, std.fs.Revision = {
  use std.fs std.ap
  if ap.equal order.revision (arr 32 byte) then {
    let status, bytes = fs.selected s order.branch
    let same = status == fs.Ok && ap.equal (sha256 bytes) order.seen
    return (if status == fs.Ok && !same then fs.Conflict else if status == fs.Invalid then fs.Full else status), bytes
  }
  let status, view = fs.exact root order.revision
  if status != fs.Ok then return (if status == fs.Missing then fs.End else crowded status), buffer 80 byte
  var origin = try view
  let read, bytes = fs.revision (ref origin)
  read, bytes
}

const MAGIC str = "GRDNREV2"

-- Which revisions the Main of the last list has. An answer for two
-- revisions never changes, but some of their saves may still be on the way.
type Compared = rec revision std.fs.Digest, merged bool

global base std.fs.Revision
global compared buffer 128 Compared

-- A folder or a note may lie beside the branches. The reviews' results are
-- branches in a folder of their own.
fn list root ref std.fs.Root, project int, events wchan Event -> std.fs.Status = {
  use std.fs
  let status, grant = fs.readonly root 1
  if status != fs.Ok then return status
  var s = try grant
  let known, main = whole (ref s)
  if known != fs.Ok then return known
  if !std.ap.equal main base then {
    trim compared
    base = main
  }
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
      let read = if pass == 0 then branch (ref s) (clone events) project row.file row.info name 0 else result (ref s) (clone events) project row.file name
      if read != fs.Ok then return read
      let closed = fs.close (ref s) row.file 0 { }
      if closed.status != fs.Ok then return closed.status
    }
  }
  var last = 0
  loop {
    let more, id, bytes = fs.late (ref s) last
    if more == fs.Missing then return fs.Ok
    if more != fs.Ok then return more
    if !send events Event { project = project, branch = id, revision = sha256 bytes, late = true } then return fs.Offline
    last = id
  }
}

-- What Main has. When its saves cannot be joined this is one of them. Main
-- has all that this one has, and may have more.
fn whole s ref std.fs.Session -> std.fs.Status, std.fs.Revision = {
  use std.fs
  let status, joined = fs.selected s fs.MAIN
  if status == fs.Ok then return status, joined
  var bytes = buffer 80 byte
  let f = fs.lookup s fs.MAIN
  if f.status != fs.Ok then return f.status, bytes
  var head = arr 80 byte
  let read, n = fs.read s f.file 0 head
  for b in head[0..n] { push bytes b }
  return read, bytes
}

fn has s ref std.fs.Session, bytes str -> bool = {
  let revision = sha256 bytes
  for c in compared { if std.ap.equal c.revision revision then return c.merged }
  let status, both = std.fs.common s base bytes
  if status != std.fs.Ok then return false
  let merged = std.ap.equal both bytes
  if compared.len == 128 then trim compared
  push compared Compared { revision, merged }
  merged
}

-- A branch without a save names none, so its body is the magic alone.
-- Two devices that saved apart leave two saves, or two assignments. Full
-- means more than one revision can join, and Invalid that something other
-- than a branch was saved there too (docs/store.md). Neither says anything
-- about the others. Then e.revision is of the entry with all its saves. It
-- names nothing to open, and changes with every save.
fn branch s ref std.fs.Session, events wchan Event, project int, file std.fs.Token, info std.fs.FileInfo, name str, reviews int -> std.fs.Status = {
  use std.fs
  if !fs.hasblob info then return fs.Ok
  var head = arr 80 byte
  let read, n = fs.read s file 0 head
  if read != fs.Ok || n < 8 || !std.ap.equal head[0..8] MAGIC then return fs.Ok
  var e = Event { project = project, branch = info.file, filesystem = info.filesystem, reviews = reviews, apart = n > 32 }
  var bytes = buffer 80 byte
  for b in head[0..n] { push bytes b }
  let more, _ = fs.head s file 1
  var one = true
  if more == fs.Ok then {
    let all, joined = fs.selected s info.file
    if all != fs.Ok && all != fs.Full && all != fs.Invalid then return all
    one = all == fs.Ok
    if one then bytes = joined
    e.apart = !one || bytes.len > 32
  }
  e.revision = if one then sha256 bytes else sha256 (encode info.revision)
  e.crowded = !one
  e.merged = one && has s bytes
  for b in name { push e.name b }
  if send events e then fs.Ok else fs.Offline
}

-- A review's folder is named by the branch it takes work from (review.name).
fn result s ref std.fs.Session, events wchan Event, project int, folder std.fs.Token, name str -> std.fs.Status = {
  use std.fs
  let source = review.source name
  if source == 0 then return fs.Ok
  let f = fs.openat s folder "candidate" fs.READ (fs.any ())
  if f.status == fs.Missing then return fs.Ok
  if f.status != fs.Ok then return f.status
  let read = branch s events project f.file f.info name source
  let closed = fs.close s f.file 0 { }
  if read != fs.Ok then read else closed.status
}

-- ---- In Home ----

-- A project Home was given. heard says that Home saw all of its branches
-- once. acting says that an order of a person's is under way, for which the
-- prompt with ticket waits, and editing that one of an agent's is. stale
-- says that the last look failed, and partial that Home had no room for
-- every branch. more collects that during a look. bare says that a new
-- project's first files could not be saved. words is the message that the
-- branch under way is made for, and empty for any other order.
type Project = rec
  name buffer 64 byte,
  filesystem arr 16 byte,
  mine int,
  root opt std.fs.Root,
  orders opt wchan Order,
  running opt task int,
  looking bool,
  acting bool,
  reading bool,
  editing bool,
  looked MonoTime,
  sent int,
  done int,
  heard bool,
  window int,
  ticket int,
  words buffer 255 byte,
  more bool,
  stale bool,
  partial bool,
  bare bool,
  late buffer LATES Late,
  later buffer LATES Late,
  links opt wchan fs.peer.Ends

-- Saves that reached a closed branch and that no close of it had seen. No
-- branch has them until somebody starts one from revision. A look collects
-- them in later, and its end shows them.
type Late = rec branch int, revision std.fs.Digest

const LATES int = 8
const LIMIT int = 8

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
  let ask, orders = channel Order 3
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
  let fresh = all[i].mine > 0 && !kept[all[i].mine - 1].begun
  let child = spawn prog main Job { project = Some (told Start { i, fresh, root, orders, clone events }) }
  if let running = child then { let _ = await running }
  if send events Event { project = i, kind = Ended } then 1 else 0
}

-- The sender ends here. Home would otherwise hold a channel record for it as
-- long as the project's cell runs, of CO_CHANNELS_MAX (lang/co.h).
fn told start Start -> rchan Start = {
  let tell, project = channel Start 1
  let _ = send tell start
  project
}

-- The cell ended. What it was asked may have been done or not.
fn ended i int = {
  let p = ref all[i]
  p.running = None
  p.orders = None
  settle i false
  p.done = p.sent
  p.looking = false
  p.reading = false
  apart.lost i
  p.editing = false
  if p.acting then answered i std.fs.Offline 0
  p.acting = false
  p.looked = monotime ()
  soon AGAIN
  std.ui.again ()
}

-- Ask again whoever has not listed a branch yet, or whose cell ended.
fn advance = {
  due = None
  if link.missing () then {
    if link.start () then {
      for i in 0..count { if all[i].mine > 0 then { let _ = offer i (who (all[i].mine - 1)) } }
    } else soon AGAIN
  }
  while mounted < kept.len && count < LIMIT {
    if !mount mounted then {
      soon AGAIN
      break
    }
    mounted = mounted + 1
  }
  for i in 0..count {
    let lost = if all[i].orders then false else true
    if !lost && all[i].heard || all[i].looking then continue
    let next = all[i].looked + AGAIN * 1sec
    if monotime () < next then {
      by next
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
    if !all[i].heard then asking all[i].name
  }
  for i in mounted..kept.len { asking kept[i].name }
}

fn asking name str = {
  var text = buffer 128 byte
  data.add128 (ref text) name
  data.add128 (ref text) " has not answered yet. Home keeps asking."
  std.ui.para text look.colors.quiet
}

-- ---- Projects of this computer ----

-- Home mounts these itself, as it mounts Personal: each is a program of its
-- own name, so its saves are in a store that no other program can open.
-- next is the first File ID that no mount was given. begun says that the
-- first files are in place. Once shared a project is never known to be this
-- computer's alone. Stopped is what an earlier Home stored for one that it no
-- longer shared.
type Sharing = enum#u32 Never#0 | On#1 | Stopped#2

type Kept = rec
  id arr 16 byte,
  next int,
  name buffer 64 byte,
  begun bool,
  sharing Sharing

persist kept buffer Kept

global volumes arr LIMIT opt cell

-- How many of them were mounted. The main loop does that, as it waits.
global mounted int

-- The window whose page shows a new project once it is there.
global maker int

-- Which of this computer's projects a version is of, or -1.
fn own v int -> int = {
  let i = find (views.filesystem v)
  if i < 0 then -1 else all[i].mine - 1
}

-- Whether nobody but the person at this computer has a version's project.
fn local v int -> bool = own v >= 0 && kept[own v].sharing == Never

fn bare v int -> bool = {
  let i = find (views.filesystem v)
  i >= 0 && all[i].bare
}

-- False when it has to be asked again. Init starts no program while it
-- waits for one to be built.
-- A mount that ended may have used any ID it was given, so no other
-- mount gets one of those.
fn mount i int -> bool = {
  var epoch = arr 16 byte
  if !randombytes epoch then return false
  let start = kept[i].next
  if start > 9223372036854775807 - fs.tree.FILES then return false
  kept[i].next = start + fs.tree.FILES
  commit kept
  let id = kept[i].id
  let tx, rx = channel std.fs.Attach 1
  let _, requests = channel drawings.volume.Request 1
  let attach, links = channel fs.peer.Ends 1
  if let child = serve i drawings.volume.Start { rx, id, start, try decode std.fs.Epoch epoch, true, requests, links } then {
    volumes[i] = Some child
    let _ = supply kept[i].name std.fs.Root { tx }
    all[count - 1].mine = i + 1
    all[count - 1].links = Some attach
    let _ = offer (count - 1) (who i)
    return true
  }
  false
}

-- A program's store goes by its name, which the source has to spell out.
-- Projects are never removed from the list, so each keeps its number.
fn serve i int, start drawings.volume.Start -> opt cell = {
  use drawings.volume
  match i {
    0 => spawn prog volume.main "project-1" start
    1 => spawn prog volume.main "project-2" start
    2 => spawn prog volume.main "project-3" start
    3 => spawn prog volume.main "project-4" start
    4 => spawn prog volume.main "project-5" start
    5 => spawn prog volume.main "project-6" start
    6 => spawn prog volume.main "project-7" start
    7 => spawn prog volume.main "project-8" start
    _ => None
  }
}

fn create pane ref files.Browser = {
  let text = pane.input[0..pane.field.len]
  if !valid text then return tell pane "Use one name of at most 64 bytes, without a slash."
  if named text then return tell pane "That name is already taken."
  if count + kept.len - mounted >= LIMIT then return tell pane "Home holds as many projects as it can."
  var k = Kept { next = 2 }
  if !randombytes k.id then return tell pane "Could not make a project. Try again."
  data.add (ref k.name) text
  keep pane.window k
  pane.editing = files.Browse
  if frame.front () == pane.window then std.ui.letgo ()
}

-- A project that a directory will fill (seed) has no first files.
fn fresh name str -> bool = {
  if !valid name || named name || count + kept.len - mounted >= LIMIT then return false
  var k = Kept { next = 2, begun = true }
  if !randombytes k.id then return false
  data.add (ref k.name) name
  keep 0 k
  true
}

fn keep window int, k Kept = {
  push kept k
  commit kept
  maker = window
  soon 0
  std.ui.again ()
}

-- ---- Projects of a paired Garden ----

-- Who has a project, by the numbers that the vault keeps with the pairings.
-- Home shares one with a Garden only while that number is here.
type Shared = rec id arr 16 byte, who link.Who

persist shared buffer Shared

fn who k int -> link.Who = {
  for s in shared { if std.ap.equal s.id kept[k].id then return s.who }
  arr std.pair.LIMIT u64
}

-- Tell the cell with the port who may have a project.
fn offer i int, w link.Who -> bool = {
  let p = ref all[i]
  let k = ref kept[p.mine - 1]
  let held = p.links
  if let volume = held then {
    p.links = Some (clone volume)
    return link.put { act = link.Carry, offer = link.Offer { k.id, k.name }, who = w, volume = Some volume }
  }
  false
}

-- An empty list also stands for a project that was never shared.
fn write k int, w link.Who = {
  var j = -1
  for i in 0..shared.len { if std.ap.equal shared[i].id kept[k].id then j = i }
  if j < 0 then push shared Shared { kept[k].id, w } else shared[j].who = w
  commit shared
}

-- While the port's cell is gone nobody gets anything, so a stop always works.
fn share k int, friend u64, on bool -> bool = {
  var w = who k
  if on then {
    if link.has w friend then return true
    var free = -1
    for i in 0..w.len { if w[i] == 0 || link.friend w[i] < 0 then free = i }
    if free < 0 then return false
    w[free] = friend
  } else for i in 0..w.len {
    if w[i] == friend then w[i] = 0
  }
  if on then {
    kept[k].sharing = On
    commit kept
  }
  write k w
  for i in 0..count { if all[i].mine == k + 1 && !offer i w && link.linked then link.stop () }
  std.ui.again ()
  true
}

-- A Garden that is gone from the vault is gone from every project.
fn forget friend u64 = {
  for k in 0..kept.len { if link.has (who k) friend then { let _ = share k friend false } }
}

-- Whether Home has a filesystem already, Personal included.
fn known id arr 16 byte -> bool = {
  for k in kept { if std.ap.equal k.id id then return true }
  find id >= 0 || std.ap.equal id drawings.disk.id || std.ap.equal id (arr 16 byte)
}

fn named text str -> bool = {
  for i in 0..count { if data.same all[i].name text then return true }
  for k in kept { if data.same k.name text then return true }
  false
}

-- Two Gardens must never give out one File ID, and neither knows what the
-- other gave. One that joins starts at a random place far from where a
-- project's first Garden counts. A File ID then has 16 digits at most.
fn join pane ref files.Browser, o link.Offer = {
  if link.news.live == 0 then return
  if count + kept.len - mounted >= LIMIT then return launch.note pane.window "Home holds as many projects as it can."
  var random = arr 8 byte
  if !randombytes random then return launch.note pane.window "Could not open the project. Try again."
  var k = Kept { id = o.filesystem, next = int (u64 1 << 40 | load u64 random 0 >> 12), begun = true, sharing = On }
  var n = 1
  loop {
    trim k.name
    if n == 1 then data.add (ref k.name) o.name else {
      data.add (ref k.name) o.name[0..look.fit o.name 60]
      data.add (ref k.name) (look.num " " n)
    }
    if !named k.name then break
    n = n + 1
  }
  var w = arr std.pair.LIMIT u64
  w[0] = link.news.live
  push shared Shared { k.id, w }
  commit shared
  keep pane.window k
}

-- What the Garden that is connected shares and this one does not have. Its Home says
-- what these are, so nothing about them is taken on trust.
fn offered pane ref files.Browser = {
  if !link.news.answered then return
  for i in 0..link.news.offers.len {
    use std.ui
    let o = link.news.offers[i]
    if known o.filesystem || !valid o.name then continue
    ui.key (300 + i)
    ui.box (apart.card false) {
      ui.para (pair.text o.name " is shared by " (pair.whose link.news.live)) look.colors.text
      ui.para "Open it to have it here too. Each Garden then gets what is saved on the other." look.colors.quiet
      if files.button 1 "Open Here" ui.icons.Plus true && pane.editing == files.Browse then join pane o
    }
  }
}

-- Who has a project of this computer, on its own page.
fn standing pane ref files.Browser, v int = {
  use std.ui
  let k = own v
  if k < 0 then return
  let w = who k
  var given = false
  for f in link.news.friends { if link.has w f.id then given = true }
  var some = false
  for f in w { if f != 0 && link.news.safe != link.Kept then some = true }
  ui.box { w = ui.FILL, padx = 8, pady = 8, gap = 4 } {
    ui.para (if given then "Each of these Gardens can change this project. While two are connected each gets what is saved on the other." else if some then "This project is shared, but Home does not know with whom right now. Nobody gets anything until it does." else if kept[k].sharing == Never then "This project is not shared with anyone." else "This project is no longer shared. A Garden that had it keeps what it got.") look.colors.quiet
    for i in 0..link.news.friends.len {
      let f = link.news.friends[i]
      let on = link.has w f.id
      ui.key (420 + i)
      ui.box { w = ui.FILL, h = 28, row = true, gap = 8, across = ui.Center } {
        look.icon ui.icons.Window look.colors.text
        files.caption f.name look.colors.text
        ui.label (if !on then "Not shared" else if link.absent kept[k].id f.id then "Has not opened it, or no longer shares it" else if link.news.live == f.id then "Connected" else "Not connected") look.colors.quiet 11 false
        ui.rect { w = ui.FILL }
        if pane.editing == files.Browse then {
          if on then {
            if files.button 1 (pair.text "Stop Sharing with " f.name "") ui.icons.Cross false then {
              let _ = share k f.id false
            }
          } else if files.button 2 (pair.text "Share with " f.name "...") ui.icons.CablePlug false then pair.edit pane files.ShareProject f.id ""
        }
      }
    }
  }
}

-- What the two questions about a Garden mean.
fn promise pane ref files.Browser -> buffer 128 byte = if pane.editing == files.ShareProject then pair.text "It goes to " (pair.whose pane.friend) "." else pair.text "This is " (pair.whose pane.friend) ". To share with it again you both have to pair."

-- The person who made a project may have gone elsewhere meanwhile.
fn welcome p ref Project = {
  let pane = files.bywindow maker
  maker = 0
  if pane.place.id != files.SYSTEMS || pane.editing != files.Browse then return
  let v = views.find { filesystem = p.filesystem, branch = std.fs.MAIN }
  if v > 0 then files.reveal pane (views.top v)
}

fn begun i int, status std.fs.Status = {
  let p = ref all[i]
  std.ui.again ()
  if p.mine == 0 then return
  p.bare = status != std.fs.Ok
  if p.bare then return
  kept[p.mine - 1].begun = true
  commit kept
}

-- One look or page's read, one action of a person's and one request of an
-- agent's can be under way, and the channel has room for all three.
fn order i int, o Order, window int, ticket int -> bool = {
  let p = ref all[i]
  if if o.kind == Files then p.editing else p.acting || o.kind == List && (p.looking || p.reading) then return false
  select {
    send p.orders o ok => if !ok then return false
    default => return false
  }
  if o.kind == Files then {
    p.editing = true
    return true
  }
  if o.kind != Find then p.sent = p.sent + 1
  if o.kind == List then p.looking = true else {
    p.acting = true
    p.window = window
    p.ticket = ticket
    trim p.words
  }
  p.looked = monotime ()
  true
}

-- A page's read starts when no look and nothing that a person asked for is
-- under way, so that what a person asks for always finds room behind it.
fn fetch i int, o Order -> bool = {
  if i < 0 || all[i].acting || all[i].looking || all[i].reading then return false
  let p = ref all[i]
  select {
    send p.orders o ok => p.reading = ok
    default => { }
  }
  p.reading
}

-- A look says what was saved before it began. What a person asks for has to
-- count a save they made a moment ago, so it waits for the look after those
-- already under way. A project that cannot look makes nobody wait.
fn next i int -> int = if i < 0 then 0 else all[i].sent + 1

fn seen i int, look int -> bool = {
  if i < 0 || all[i].done >= look then return true
  let lost = if all[i].orders then false else true
  if !lost then { let _ = order i { } 0 0 }
  lost
}

fn find filesystem arr 16 byte -> int = {
  for i in 0..count { if std.ap.equal all[i].filesystem filesystem then return i }
  -1
}

-- Whether a version that cannot be opened may still arrive. Until a project
-- answers Home knows it by its name.
fn silent v int -> bool = {
  let i = find (views.filesystem v)
  if i >= 0 then return !all[i].heard
  for j in 0..count {
    if !all[j].heard && data.same all[j].name (views.title (views.home v)) then return true
  }
  for j in mounted..kept.len {
    if data.same kept[j].name (views.title (views.home v)) then return true
  }
  false
}

-- A wait covers one file and there is none for a folder, so look again
-- while a page of the project is on screen.
const AGAIN int = 2

-- When a page wants to be drawn again to look.
global due opt MonoTime

fn soon seconds int = by (monotime () + seconds * 1sec)

fn by when MonoTime = {
  if let t = due then if t <= when then return
  due = Some when
}

fn shown v int = {
  let i = if v == views.PERSONAL then -1 else find (views.filesystem v)
  if i < 0 then return
  if all[i].stale && all[i].heard then std.ui.box { w = std.ui.FILL, padx = 20, pady = 8 } {
    std.ui.para "Home could not look for newer saves and keeps trying. Closing a window of this project can help." look.colors.quiet
  }
  let p = ref all[i]
  let next = p.looked + AGAIN * 1sec
  if !p.looking && monotime () < next then return by next
  if !p.looking then { let _ = order i { } 0 0 }
  soon AGAIN
}

-- A project that is slow to look leaves time for a page's read too.
fn take e ref Event = {
  let p = ref all[e.project]
  if e.kind == Ended then return ended e.project
  if e.kind == Begin then return begun e.project e.status
  if e.kind == Files then p.editing = false
  if e.kind == Files || e.kind == Piece then return
  if e.kind == Versions then {
    p.reading = false
    return apart.take e
  }
  if e.branch != 0 then return arrive e.project e
  if e.kind == List then p.looking = false else p.acting = false
  if e.kind == Find then return found e
  p.done = p.done + 1
  p.looked = monotime ()
  std.ui.again ()
  p.stale = !e.listed
  settle e.project e.listed
  if e.kind == Close && e.status == std.fs.Ok then gone (views.find { filesystem = p.filesystem, branch = e.made })
  if !p.heard then soon AGAIN
  if e.kind != List then answered e.project e.status e.made
}

-- The end of a look. A branch that did not arrive in a whole one is closed.
fn settle i int, whole bool = {
  let p = ref all[i]
  if whole then {
    p.heard = true
    p.partial = p.more
    p.late = p.later
    if p.mine == kept.len && maker != 0 then welcome p
  }
  p.more = false
  trim p.later
  for v in views.PERSONAL + 1..views.all.len {
    if views.exact v || !std.ap.equal views.all[v].selector.filesystem p.filesystem then continue
    if whole && !views.all[v].arrived then gone v
    views.all[v].arrived = false
  }
  if whole && !p.partial then agents.keep { filesystem = p.filesystem } true
}

-- The result of a finished review only gets a row if it had one. Branches
-- come first, so an unfinished review without one is of a closed branch.
fn arrive i int, e ref Event = {
  let p = ref all[i]
  if e.late then {
    if p.later.len < LATES then push p.later Late { e.branch, e.revision }
    return
  }
  p.filesystem = e.filesystem
  let s = views.Selector { filesystem = e.filesystem, branch = e.branch }
  var v = views.find s
  var name = e.name
  if e.reviews != 0 then {
    if v < 0 && e.merged then return
    var source = views.find { filesystem = e.filesystem, branch = e.reviews }
    if source < 0 then source = views.show { filesystem = e.filesystem, branch = e.reviews } p.name (nameless e.reviews) views.PERSONAL
    if source < 0 then {
      p.more = true
      return
    }
    v = review.admit source e.name e.branch
    name = review.called source v e.name
  } else if v < 0 || !views.granted v then if let root = lend i then v = views.admit s p.name e.name root
  if v < 0 then {
    p.more = true
    return
  }
  views.saved v name e.revision e.apart
  views.all[v].crowded = e.crowded
  views.all[v].merged = e.merged
  views.all[v].arrived = true
}

-- A closed branch whose name Home never saw. Its number stays its own, on
-- every computer that has the project.
fn nameless branch int -> buffer 64 byte = look.num "Closed branch " branch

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
  files.NewTalk => if !local v && unsaved v then "It gets a branch of its own, named after your first words. Everyone who has this project sees that name. Text not saved yet stays in its window." else if !local v then "It gets a branch of its own, named after your first words. Everyone who has this project sees that name." else if unsaved v then "It gets a branch of its own, from the last save here. Text not saved yet stays in its window." else "It gets a branch of its own, so what is here stays as it is until a review puts the change in."
  files.NewBranch => if unsaved v then "It starts from the last save. Text not saved yet stays in its window." else "It starts from exactly what this version shows."
  files.KeepVersion => if local v then "It becomes this file's text. The other versions stay in the project's history." else "It becomes this file for everyone who has this project. The other versions stay in the project's history."
  files.ShareProject => "That Garden can then have this whole project with its history, and change everything in it."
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
fn valid text str -> bool = {
  for b in text { if b == 47 || b < 32 then return false }
  text.len > 0 && text.len <= 64
}

-- A branch's name from the first words that a person wrote, and a number
-- when the project has that name. They can rename it on its page.
const BRIEF int = 32

fn brief filesystem arr 16 byte, text str -> buffer 64 byte = {
  var words = buffer 64 byte
  var end = 0
  for i in 0..text.len {
    let b = text[i]
    if b == 10 || i == BRIEF then break
    if b != 32 then end = i + 1
  }
  if text.len > BRIEF && end == BRIEF && text[BRIEF] != 32 then {
    var i = BRIEF - 1
    while i > 0 && text[i] != 32 { i = i - 1 }
    if i > 0 then end = i
  }
  end = look.fit text end
  while end > 0 && mark text[end - 1] { end = end - 1 }
  for b in text[0..end] {
    if words.len > 0 || b != 32 then push words (if b == 47 || b < 32 then 45 else b)
  }
  if words.len == 0 then return words
  if words[0] >= 97 && words[0] <= 122 then words[0] = words[0] - 32
  var name = words
  for n in 2..views.LIMIT + 2 {
    if !taken filesystem name then break
    name = words
    data.add (ref name) " "
    data.add (ref name) (look.num "" n)
  }
  name
}

fn mark b byte -> bool = b == 32 || b == 33 || b == 44 || b == 46 || b == 58 || b == 59 || b == 63

fn taken filesystem arr 16 byte, name str -> bool = {
  for v in views.PERSONAL + 1..views.all.len {
    if !views.all[v].closed && std.ap.equal (views.filesystem v) filesystem && data.same views.all[v].name name then return true
  }
  false
}

fn submit pane ref files.Browser, action files.Action = {
  let v = (views.node pane.place.id).view
  let i = find (views.filesystem v)
  if i < 0 || waits pane i then return
  if action == files.ShareProject then {
    let k = own v
    if k < 0 || link.friend pane.friend < 0 || !share k pane.friend true then return tell pane (refusal std.fs.Busy)
    pane.editing = files.Browse
    return
  }
  let s = views.all[v].selector
  let kind = if action == files.NewBranch || action == files.NewTalk then Fork else if action == files.RenameBranch then Rename else if action == files.KeepVersion then Keep else Close
  var o = Order { kind = kind, branch = s.branch, revision = s.revision, seen = views.all[v].revision, request = std.session.request () }
  if kind == Keep then {
    let p = apart.page pane (views.node pane.place.id).entry.id
    o.file = p.file
    o.seen = p.chosen
    o.expected = p.expected
    return asks pane i o
  }
  let text = pane.input[0..pane.field.len]
  if action == files.NewTalk then {
    o.name = brief (views.filesystem v) text
    if o.name.len == 0 then return tell pane "Write what you want to change first."
  }
  if kind != Close && action != files.NewTalk && !valid text then return tell pane (refusal std.fs.Invalid)
  if kind == Fork && views.full () then return tell pane "Home shows as many versions as it can. No branch was made."
  if action != files.NewTalk then data.add (ref o.name) text
  asks pane i o
  if action == files.NewTalk && waits pane i then for b in text { push all[i].words b }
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

-- Home stays where it is while a prompt is open. A refused choice between
-- versions was between others than the page shows now, so its prompt ends.
-- The branch is there even if the person took the prompt away. Then the
-- words wait in its message box.
fn answered i int, status std.fs.Status, made int = {
  use std.fs std.ui
  let p = ref all[i]
  let pane = files.bywindow p.window
  ui.again ()
  let waited = pane.ticket == p.ticket && pane.editing != files.Browse
  let words = p.words
  trim p.words
  let v = if made == 0 then -1 else views.find { filesystem = p.filesystem, branch = made }
  if words.len > 0 && status == fs.Ok && v > 0 then home.work.begin v words waited
  if !waited then {
    if words.len > 0 && status == fs.Ok && v < 0 then launch.note p.window "The branch was made, but its first message was not kept."
    return
  }
  if words.len > 0 && status == fs.Occupied then return tell pane "This project has that name already. Press Start again, or begin with other words."
  if status == fs.Full && made != 0 && (pane.editing == files.NewBranch || pane.editing == files.NewTalk) then return tell pane "Saves were made apart here that Home cannot join, so no branch can start from it yet."
  if status == fs.Missing && pane.editing == files.KeepVersion then return tell pane "This file is no longer here."
  let chose = pane.editing == files.KeepVersion
  if status == fs.Conflict && chose then {
    pane.editing = files.Browse
    return launch.note pane.window "Another save of this file arrived first, so nothing changed. This page shows what is here now."
  }
  if status != fs.Ok then return tell pane (refusal status)
  if chose then launch.note pane.window ""
  let forks = pane.editing == files.NewBranch || pane.editing == files.NewTalk
  if forks && v < 0 then return tell pane "The branch was made. Home will show it when it can."
  pane.editing = files.Browse
  if frame.front () == p.window then ui.letgo ()
  if forks then files.reveal pane (if words.len > 0 then views.conversation v else views.top v)
}

const NOTHING str = "This link leads to nothing you can open. The branch may be closed, or you may not have access."

-- A link to a revision needs no branch that still shows it. Ask the
-- project first, so that a link to nothing leaves no row behind.
fn seek pane ref files.Browser, s views.Selector = {
  let i = find s.filesystem
  if i < 0 then return tell pane NOTHING
  if !waits pane i then asks pane i { kind = Find, revision = s.revision }
}

const CROWDED str = "Home shows as many versions as it can. It can open this after a restart."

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
fn found e ref Event = {
  let p = ref all[e.project]
  let pane = files.bywindow p.window
  std.ui.again ()
  let s = views.Selector { filesystem = p.filesystem, revision = e.revision }
  if pane.ticket != p.ticket || pane.editing != files.OpenLink then return
  if !links.names pane s then return trim pane.note
  if e.status == std.fs.Missing then return tell pane NOTHING
  if e.status == std.fs.Busy then return tell pane (refusal e.status)
  if e.status != std.fs.Ok then return tell pane "The project did not answer. Try the link again."
  if reveal e.project s.revision < 0 then return tell pane CROWDED
  if files.busy then return tell pane "Home is busy. Try again."
  files.ask pane files.OpenLink
}

-- ---- Saves that came after a close ----

fn late v int -> bool = {
  let i = find (views.filesystem v)
  i >= 0 && all[i].late.len > 0
}

-- On the project's page. Home knows a closed branch's name only when it
-- showed the branch before it was closed or keeps its conversation.
fn lates pane ref files.Browser, v int = {
  let i = find (views.filesystem v)
  if i < 0 then return
  for k in 0..all[i].late.len {
    use std.ui
    let one = all[i].late[k]
    let known = views.find { filesystem = all[i].filesystem, branch = one.branch }
    let named = known >= 0 && !data.same views.all[known].name (nameless one.branch)
    var text = buffer 512 byte
    data.addtext (ref text) (if named then views.all[known].name else "A branch")
    data.addtext (ref text) " was closed, and saves made in it while apart arrived afterwards. They are in no branch. Start one from them to go on with that work."
    if !named then {
      data.addtext (ref text) " Home does not know the closed branch's name, only its number, "
      data.addtext (ref text) (look.num2 one.branch ".")
    }
    ui.key (200 + k)
    ui.box (apart.card false) {
      ui.para text look.colors.text
      if files.button 1 "New Branch..." ui.icons.Branch false && pane.editing == files.Browse then {
        let made = reveal i one.revision
        if made < 0 then launch.note pane.window CROWDED else {
          files.reveal pane (views.top made)
          files.edit pane files.NewBranch ""
        }
      }
    }
  }
}

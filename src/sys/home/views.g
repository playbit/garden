-- A view is one state of a filesystem that Home may open: Main, a branch
-- by its stable ID, or one exact revision. A file keeps its FileRef in
-- every view, so a FileRef alone cannot say which work a person chose.
-- Views are numbered in the order they were supplied and a number is
-- never reused. A visit, a live owner and a late answer therefore still
-- name the view they began in after a branch is retired or replaced.
type Selector = rec filesystem arr 16 byte, branch int, revision arr 32 byte

-- revision is the one a branch showed when Home last looked. apart says that
-- people saved there while they could not see each other's work, and
-- arrived that the look under way found it. merged says that Main has every
-- save from here. The result of a review is a branch too: review names it
-- and source is the view of the branch whose work it takes in
-- (sys.home.review).
type View = rec
  selector Selector,
  name buffer 64 byte,
  revision arr 32 byte,
  apart bool,
  crowded bool,
  closed bool,
  arrived bool,
  merged bool,
  source int,
  review buffer 64 byte

-- A closed branch that has a conversation keeps its view, and Home keeps
-- 64 conversations.
const LIMIT int = 128

-- Home's own volume is the first view. Its worker holds the root.
const PERSONAL int = 0

global all buffer LIMIT View

-- What Home was given for each. None once access ended.
global roots arr LIMIT opt std.fs.Root

-- What a person selected, before or after following an alias in its view.
type Target = rec view int, file int

fn equal a Target, b Target -> bool = a.view == b.view && a.file == b.file
fn filesystem v int -> arr 16 byte = if v == PERSONAL then drawings.disk.id else all[v].selector.filesystem

-- An exact revision accepts no writes and never changes.
fn exact v int -> bool = v != PERSONAL && !std.ap.equal all[v].selector.revision (arr 32 byte)

fn same a Selector, b Selector -> bool = std.ap.equal (encode a) (encode b)
fn full -> bool = all.len == LIMIT || nodes.len + 3 > NODES

fn find s Selector -> int = {
  for v in PERSONAL + 1..all.len { if same all[v].selector s then return v }
  -1
}

-- Supplying the same selection again restores its number, and with it
-- the owners that are still open. A new branch has a new ID, so it can
-- take the name of a retired one without taking its number.
fn admit s Selector, project str, name str, root std.fs.Root -> int = supply s project name root PERSONAL

fn supply s Selector, project str, name str, root std.fs.Root, source int -> int = {
  let v = show s project name source
  if v < 0 then return -1
  var label = buffer 255 byte
  for b in project { push label b }
  (node (home v)).entry.name = label
  roots[v] = Some root
  all[v].closed = false
  if data.live then recall ()
  v
}

-- A conversation outlives access to its branch. Show the branch it
-- belongs to, which opens nothing until it is supplied. Keep the name
-- a branch has now for the day its access ends.
fn recall = {
  var renamed = false
  for t in 0..data.threads.len {
    let th = ref data.threads[t]
    if th.state != data.Project then continue
    let s = Selector { filesystem = th.filesystem, branch = th.branch }
    var v = find s
    if v < 0 then v = show s th.project th.origin PERSONAL
    if v < 0 then continue
    let project = look.words (title (home v))
    if data.same th.origin all[v].name && data.same th.project project then continue
    th.origin = all[v].name
    th.project = project
    renamed = true
  }
  if renamed then data.save ()
}

-- Rows keep the order they were added in. Every project has Main, so its
-- row comes first, also before the project answers.
fn show s Selector, project str, name str, source int -> int = {
  if all.len == 0 then push all View { }
  let main = Selector { filesystem = s.filesystem, branch = std.fs.MAIN }
  if find main < 0 then { let _ = add main project "Main" PERSONAL }
  add s project name source
}

fn add s Selector, project str, name str, source int -> int = {
  var v = find s
  if v < 0 then {
    if full () then return -1
    v = all.len
    push all View { selector = s, source = source }
    var parent = if source != PERSONAL then top source else 0
    var p = firstproject
    while parent == 0 && p != 0 {
      if std.ap.equal (filesystem (node p).view) s.filesystem then parent = p
      p = (node p).next
    }
    if parent == 0 then {
      parent = put { parent = files.SYSTEMS, kind = Project, view = v, state = data.Filled, listing = Listed }
      for b in project { push (node parent).entry.name b }
    }
    let whole = put { parent = parent, kind = State, view = v, listing = Listed, entry = files.Entry { id = 1 } }
    if !exact v && source == PERSONAL then {
      let t = put { parent = whole, kind = Talk, view = v, state = data.Filled, listing = Listed }
      for b in "Conversation" { push (node t).entry.name b }
    }
    relink ()
  }
  trim all[v].name
  data.add (ref all[v].name) name
  std.ui.again ()
  v
}

-- Open programs keep the sessions they were granted. Home opens nothing
-- more in this view until it is supplied again.
fn withdraw v int = {
  roots[v] = None
  if seen.target.view == v then seen = Seen { }
  std.ui.again ()
}

-- What a branch shows now. A new save makes Home read its folders again.
fn saved v int, name str, revision std.fs.Digest, apart bool = {
  let w = ref all[v]
  if !data.same w.name name then {
    trim w.name
    data.add (ref w.name) name
    if data.live then recall ()
    std.ui.again ()
  }
  if std.ap.equal w.revision revision && w.apart == apart then return
  w.revision = revision
  w.apart = apart
  for i in 0..nodes.len {
    if nodes[i].view != v || leaf (key i) || nodes[i].kind == Project then continue
    if nodes[i].state == data.Asked then nodes[i].late = true else nodes[i].state = data.Unasked
  }
  std.ui.again ()
}

-- A project's root opens any of its branches, so every session names the
-- view it is for. No window gets the root. Home's own cells do, the
-- project's and the one that starts an editor.
fn scope v int -> std.fs.Digest = if v == PERSONAL then arr 32 byte else if exact v then all[v].selector.revision else std.fs.branchview all[v].selector.branch

fn granted v int -> bool = v == PERSONAL || (if roots[v] then true else false)

-- Every open asks here again, also when a warm owner could answer.
fn root v int -> opt std.fs.Root = {
  let table = ref roots
  let supplied = table[v]
  if let held = supplied then {
    table[v] = Some std.fs.Root { clone held.tx }
    return Some held
  }
  None
}

-- ---- The browser's rows ----

type Kind = enum#u32 Project#0 | State#1 | Folder#2 | File#3 | Talk#4

-- A link can lead to a file before its folder was read. A file that left
-- its folder keeps its row for Back. Only listed rows are shown.
type Listing = enum#u32 Unlisted#0 | Listed#1 | Gone#2

-- child is the first listed row in a folder and next the one after a row in
-- the same folder (relink). chain is the next row with the same place in
-- heads. toggled has a flag for each browser window.
type Node = rec
  parent int,
  child int,
  next int,
  chain int,
  kind Kind,
  view int,
  state data.LoadState,
  listing Listing,
  late bool,
  toggled arr files.BROWSERS bool,
  entry files.Entry

-- Rows take memory as they are made and never give it back. The versions
-- that a project shows at once have room for 16,384 files and folders, so
-- three projects that are full fit, with one version open of each.
const NODES int = 65536

-- Folders leave this many rows for the branches and reviews of later.
const SPARE int = 64

global nodes buffer Node
global firstproject int

-- The newest row of those whose view and file give the same place. A full
-- table has 16 rows to a place.
const HEADS int = 4096

global heads arr HEADS int

fn headof t Target -> int = (t.file % HEADS + 97 * t.view) % HEADS

fn put n Node -> int = {
  let id = key nodes.len
  let row = push nodes n
  if n.kind != Project && n.kind != Talk then {
    let head = ref heads[headof Target { n.view, n.entry.id }]
    row.chain = copy head
    head = id
  }
  id
}

-- Rows are in their folder in the order they were made.
fn relink = {
  for i in 0..nodes.len {
    nodes[i].child = 0
    nodes[i].next = 0
  }
  firstproject = 0
  for k in 0..nodes.len {
    let id = key (nodes.len - 1 - k)
    let n = node id
    if n.listing != Listed then continue
    if n.kind == Project then {
      n.next = firstproject
      firstproject = id
    } else {
      let folder = node n.parent
      n.next = folder.child
      folder.child = id
    }
  }
}

-- These rows continue the negative IDs below the Source nodes.
fn dynamic id int -> bool = id <= key 0 && id > key NODES

fn index id int -> int = -id - files.BUILTINS - sources.LIMIT - 1
fn key i int -> int = -files.BUILTINS - sources.LIMIT - 1 - i
fn node id int -> ref Node = ref nodes[index id]

fn place t Target -> int = {
  var id = heads[headof t]
  while id != 0 && ((node id).view != t.view || (node id).entry.id != t.file) {
    id = (node id).chain
  }
  id
}

-- The row of a version itself, which is its first folder.
fn top v int -> int = place Target { v, 1 }

fn conversation v int -> int = {
  for i in 0..nodes.len { if nodes[i].kind == Talk && nodes[i].view == v then return key i }
  0
}

-- The row for a file, made when nothing has listed it. Until its folder
-- is read it has the name it was opened by. The version's own row stands
-- in when there is no room for one.
fn visit t Target, name str -> int = {
  let row = place t
  if row != 0 then return row
  if nodes.len == NODES then return top t.view
  var entry = files.Entry { view = t.view, id = t.file }
  for b in name { push entry.name b }
  if name.len == 0 then { for b in look.num "File " t.file { push entry.name b } }
  put { parent = top t.view, kind = File, view = t.view, entry = entry }
}

fn title id int -> str = {
  let n = node id
  if n.kind == State then return all[n.view].name
  n.entry.name
}

fn folder id int -> bool = !leaf id

-- Whether a row is something a branch holds, not what Home puts beside it.
fn inside id int -> bool = (node id).kind == File || (node id).kind == Folder

fn leaf id int -> bool = (node id).kind == File || (node id).kind == Talk

-- ---- The conversation of a branch ----

fn talk id int -> bool = dynamic id && (node id).kind == Talk
fn thread v int -> int = data.talk all[v].selector.filesystem all[v].selector.branch

-- Whether a conversation takes messages, from a person or an agent. A
-- project's does while Home may open its branch.
fn open t int -> bool = {
  let th = ref data.threads[t]
  if th.state != data.Project then return true
  let v = find { filesystem = th.filesystem, branch = th.branch }
  v >= 0 && granted v
}

fn say v int, text str -> bool = {
  if !granted v then return false
  let s = all[v].selector
  data.discuss s.filesystem s.branch (title (home v)) all[v].name text
}

fn symbol id int, open bool -> std.ui.icons.Icon = {
  use std.ui.icons
  let n = node id
  match n.kind {
    Project => icons.Volume
    State => if exact n.view then icons.BookOpen else icons.Branch
    Folder => if open then icons.FolderOpen else icons.Folder
    File => if n.entry.desktop then icons.ArrowNorthEast else icons.File
    Talk => icons.Talk
  }
}

-- ---- Reading a folder ----

-- One folder at a time, on the file worker. The last complete listing
-- stays on screen until the next one has every entry.
global reading int

fn want id int = {
  let n = node id
  if reading != 0 || n.state != data.Unasked || !granted n.view then return
  select {
    send files.requests files.ReadFolder ok => if ok then {
      reading = id
      n.state = data.Asked
    }
    default => { }
  }
}

fn refresh id int = {
  let n = node id
  if !leaf id && n.state != data.Asked then n.state = data.Unasked
  std.ui.again ()
}

-- A row belongs to its file, not to its name or position. A rename keeps
-- the row and every visit to it. A file that left the folder keeps its
-- row for Back but is no longer listed.
-- Two moves can make an old listing the parent of its own parent.
-- This folder's place is unknown then, until the version is read.
-- A listing too long for the table changes nothing, so the last complete
-- one stays.
fn listed ok bool, staged ref buffer files.Entry = {
  let id = reading
  let n = node id
  let view = n.view
  reading = 0
  n.state = if n.late then data.Unasked else if ok then data.Filled else data.Refused
  n.late = false
  std.ui.again ()
  if !ok then return
  var fresh = 0
  for i in 0..staged.len { if place Target { view, staged[i].id } == 0 then fresh = fresh + 1 }
  if fresh > 0 && nodes.len + fresh > NODES - SPARE then {
    n.state = data.Refused
    return
  }
  var old = n.child
  while old != 0 {
    if inside old then (node old).listing = Gone
    old = (node old).next
  }
  for i in 0..staged.len {
    let item = staged[i]
    var where = place Target { view, item.id }
    if where == 0 then where = put { view = view, kind = (if item.folder then Folder else File), entry = item }
    let row = node where
    var up = id
    while up != 0 && up != where { up = if dynamic up then (node up).parent else 0 }
    if up == where then {
      let whole = top view
      n.parent = whole
      n.listing = Unlisted
      if (node whole).state == data.Filled then (node whole).state = data.Unasked
    }
    row.parent = id
    row.listing = Listed
    let interrupted = row.entry.interrupted
    row.entry = item
    row.entry.interrupted = interrupted
  }
  relink ()
}

-- Every request takes its own session, so ending a view's grant leaves
-- nothing of Home's behind in it. Programs get their grants from the root.
fn enter v int -> std.fs.Status, opt std.fs.Root, opt std.fs.Session = {
  if let held = root v then {
    var base = held
    let status, access = std.fs.connect (ref base) std.fs.ReadOnly (scope v) 1
    return status, Some base, access
  }
  std.fs.Missing, None, None
}

-- The file worker's entries become rows at once, and their memory goes.
fn readfolder = {
  var staged = buffer files.Entry
  let ok = collect (ref staged) == std.fs.Ok
  listed ok (ref staged)
}

fn collect staged ref buffer files.Entry -> std.fs.Status = {
  use std.fs
  let folder = (node reading).entry.id
  let view = (node reading).view
  let status, _, access = enter view
  if status != fs.Ok then return status
  var s = try access
  let parent = fs.lookup (ref s) folder
  if parent.status != fs.Ok then return parent.status
  let it = fs.list (ref s) parent.file
  if it.status != fs.Ok then return it.status
  loop {
    var row = fs.next (ref s) it.file
    if row.status == fs.End then return fs.Ok
    if row.status != fs.Ok then return row.status
    if staged.len == NODES then return fs.Full
    let checked, e = drawings.describe (ref s) (ref row) view (if row.info.alias then true else false)
    if checked != fs.Ok then return checked
    push staged e
    let closed = fs.close (ref s) row.file 0 { }
    if closed.status != fs.Ok then return closed.status
  }
}

-- ---- Opening ----

-- A file without a program opens in the text editor. Follow an alias
-- now, in the view the person chose, rather than trusting its last row.
global text opt Target

-- An exact revision has no owner to open. Home shows its content.
type Seen = rec
  target Target,
  drawing bool,
  size int,
  shown int,
  text buffer 4096 byte

global seen Seen

-- The page may still show the last drawing while this one is read.
fn inspect row files.Entry, s ref std.fs.Session -> std.fs.Status, bool = {
  use std.fs std.ap
  text = None
  let file = fs.lookup s row.id
  if file.status != fs.Ok then return file.status, false
  if !ap.equal file.info.filesystem (filesystem row.view) then return fs.CrossFilesystem, false
  let session = ap.equal file.info.kind std.session.KIND
  if !exact row.view then {
    if session then return (fs.close s file.file 0 { }).status, false
    if !fs.hasblob file.info then return fs.Invalid, false
    text = Some Target { row.view, file.info.file }
    return fs.Ok, true
  }
  if !granted row.view then return fs.Missing, false
  let target = Target { row.view, row.id }
  if session then {
    let status, record = std.session.inspect s file
    if status == fs.Ok then drawings.adoption.thumbnail s file record.entry
    if !granted row.view then return fs.Missing, true
    seen = if status == fs.Ok then Seen { target = target, drawing = true } else Seen { }
    return status, true
  }
  seen = Seen { target = target }
  let status = preview s file
  if status != fs.Ok then seen = Seen { }
  status, true
}

-- Every line is an element of the page, which has room for only so many.
const LINES int = 200

fn lines s str -> int = {
  var end = 0
  for _ in 0..LINES {
    let _, next = std.text.line_break.paragraph s end
    end = next
    if end >= s.len then break
  }
  end
}

-- Enough of the text to recognise it. Never end inside a character.
fn preview s ref std.fs.Session, file std.fs.Result -> std.fs.Status = {
  use std.fs
  if !fs.hasblob file.info then return fs.Invalid
  seen.size = load int file.info.descriptor 8
  var bytes = arr fs.CHUNK byte
  while seen.text.len < seen.size && seen.text.len < 4096 {
    let status, n = fs.read s file.file seen.text.len bytes
    if status != fs.Ok then return status
    if n == 0 then return fs.Damaged
    for b in bytes[0..n] { if seen.text.len < 4096 then push seen.text b }
  }
  seen.shown = seen.text.len
  let few = lines seen.text[0..seen.shown]
  if few < seen.shown then seen.shown = few else if seen.size > seen.shown then {
    while seen.shown > 4092 && seen.text[seen.shown - 1] & 192 == 128 {
      seen.shown = seen.shown - 1
    }
    if seen.text[seen.shown - 1] >= 192 then seen.shown = seen.shown - 1
  }
  fs.Ok
}

fn opens id int -> bool = {
  let n = node id
  n.kind == File && n.listing != Gone && granted n.view && !n.entry.conflict
}

-- ---- The outline ----

fn child id int -> int = shown (node id).child
fn after id int -> int = shown (node id).next

-- Nobody can begin a conversation on a closed branch.
fn shown id int -> int = {
  var row = id
  while row != 0 && (node row).kind == Talk && all[(node row).view].closed && spoken (node row).view == 0 {
    row = (node row).next
  }
  row
}

-- Depth-first without recursion: descend, else go to the next sibling of
-- the closest row that has one.
fn tree pane ref files.Browser, rows ref buffer int, start int, selected int -> int = {
  var chosen = selected
  var id = start
  loop {
    if id == pane.place.id then chosen = rows.len
    push rows id
    var next = 0
    if files.expanded pane id then {
      if (node id).state == data.Unasked then want id
      next = child id
    }
    while next == 0 {
      if id == start then return chosen
      next = after id
      if next == 0 then id = (node id).parent
    }
    id = next
  }
}

fn outline pane ref files.Browser, rows ref buffer int, selected int -> int = {
  var chosen = selected
  if files.depth files.SYSTEMS pane.place.root < 0 || !files.expanded pane files.SYSTEMS then return chosen
  if pane.place.root == files.GARDEN && !files.expanded pane files.GARDEN then return chosen
  var id = firstproject
  while id != 0 {
    chosen = tree pane rows id chosen
    id = (node id).next
  }
  chosen
}

-- ---- The pages ----

-- Where a row belongs. Two versions of a project hold files with the
-- same names, so every file and window also names its version.
fn location id int -> buffer 255 byte = {
  let n = node id
  var label = buffer 255 byte
  let project = if n.kind == Project then id else home n.view
  for b in title project { if label.len < 64 then push label b }
  if n.kind != Project then {
    for b in "   /   " { push label b }
    for b in all[n.view].name { push label b }
  }
  label
}

fn home v int -> int = {
  var id = top v
  while id != 0 && (node id).kind != Project { id = (node id).parent }
  id
}

fn iscode name str -> bool = name.len > 2 && data.same name[name.len - 2..name.len] ".g"

-- The file's place in its project, which gives a G file its namespace.
-- Empty while Home has not read a folder above it.
fn path t Target -> buffer 255 byte = {
  var whole = buffer 255 byte
  var id = place t
  while id != 0 && inside id {
    let n = node id
    var longer = n.entry.name
    if n.listing != Listed || longer.len + 1 + whole.len > 255 then return buffer 255 byte
    if whole.len > 0 then push longer 47
    for b in whole { push longer b }
    whole = longer
    id = n.parent
  }
  whole
}

-- A title holds 64 bytes. When the two do not fit, half goes to each.
fn caption t Target -> buffer 64 byte = {
  let version = all[t.view].name
  let row = place t
  var name = buffer 255 byte
  if row != 0 then name = (node row).entry.name
  let ending = look.fit version (look.max 28 (56 - name.len))
  var label = buffer 64 byte
  data.add (ref label) name[0..look.fit name (64 - 8 - ending)]
  data.add (ref label) "   ·   "
  data.add (ref label) version[0..ending]
  label
}

fn state v int -> str = {
  if all[v].closed then return if spoken v > 0 then "This branch is closed. Its conversation can still be read." else "This branch is closed."
  if !granted v then return if projects.silent v then "This project has not answered yet." else "You do not have access to this version."
  if exact v then return "This revision never changes."
  if all[v].source != PERSONAL then return if projects.local v then "This project is not shared with anyone. You can open and edit this result." else "Everyone who has this project can open and edit this result."
  if projects.bare v then return "The first files of this project could not be saved. Home tries again the next time it starts."
  if projects.local v then return "This project is not shared with anyone."
  if all[v].apart then return "People saved here while apart. Everything they saved is kept, and everyone who has this project can see it."
  "Everyone who has this project can see what is saved here."
}

fn info id int -> str = {
  let n = node id
  if n.listing == Gone then return "No longer in this version"
  if !granted n.view then return "No access"
  if n.entry.conflict then return "Several versions"
  if exact n.view then return "Read only"
  let i = files.attached (files.target n.entry)
  if i >= 0 then return if files.sheets[i].unsaved then "Unsaved" else if files.sheets[i].scene != 0 then "Open" else "Running"
  if launch.editing (files.target n.entry) >= 0 then return "Open"
  if n.entry.interrupted then "Stopped unexpectedly" else "Closed"
}

-- What an agent wrote and what a program printed can be long. What
-- stops them is above, and does not scroll away.
fn view pane ref files.Browser, w int = {
  use std.ui
  let id = pane.place.id
  let n = node id
  ui.box { row = true, w = ui.FILL, h = 40, padx = 20, across = ui.Center } {
    files.caption (location id) look.colors.quiet
    if n.kind == Talk then tools pane n.view
  }
  files.rule ()
  projects.shown n.view
  if n.kind == Talk then {
    ui.box { w = ui.FILL, padx = 20 } {
      review.progress pane n.view
      versions.runlist pane n.view ""
    }
    return work.conversation pane w (thread n.view)
  }
  if n.kind == File then return file pane id w
  if n.kind == State || !granted n.view then ui.box { w = ui.FILL, padx = 20, pady = 12, gap = 6 } {
    ui.para (state n.view) look.colors.quiet
    if n.kind == State then {
      launch.refusal pane.window
      review.standing pane n.view
      versions.runlist pane n.view ""
    }
  }
  if n.kind == State then {
    agents.view n.view
    tests.view n.view
  }
  if n.state == data.Unasked then want id
  if long id then return contents pane id
  let closed = n.kind != Project && all[n.view].closed
  ui.box { w = ui.FILL, h = ui.FILL, padx = 12, pady = 6, scroll = true } {
    if n.kind == State then ui.box { w = ui.FILL, padx = 8, gap = 6 } {
      tests.requests pane n.view
      tests.list pane n.view
    }
    if n.kind == Project then {
      launch.refusal pane.window
      projects.standing pane n.view
      projects.lates pane n.view
    }
    if n.kind == State && granted n.view then apart.standing pane n.view
    if n.kind == State && all[n.view].source != PERSONAL then review.page pane n.view (w - 24)
    var found = 0
    var row = child id
    while row != 0 {
      if n.kind == Project || inside row then found = found + 1
      row = after row
    }
    if found > 0 && n.state == data.Refused && !closed then ui.box { pad = 8 } {
      ui.text "Could not read this folder again. These are the files it had." look.colors.quiet
    }
    row = child id
    var shown = 0
    while row != 0 && shown < FEW {
      files.link pane row (note row) ""
      if inside row then shown = shown + 1
      row = after row
    }
    if row != 0 then ui.box { pad = 8 } {
      ui.para "There is more here. The list on the left of a wide window has all of it." look.colors.quiet
    }
    if found == 0 && !closed then ui.box { pad = 8 } {
      ui.text (if n.state == data.Filled then "Empty" else if n.state == data.Refused || !granted n.view then "Could not read this folder." else "Reading...") look.colors.quiet
    }
  }
}

-- A page with more than its files is drawn whole, so it has this many of them.
const FEW int = 128

fn long id int -> bool = dynamic id && (node id).kind == Folder && child id != 0

-- A folder can hold many files, and only those in view are drawn.
fn contents pane ref files.Browser, id int = {
  use std.ui
  var entries = buffer int
  var row = child id
  while row != 0 {
    push entries row
    row = after row
  }
  if (node id).state == data.Refused then ui.box { padx = 20, pady = 8 } {
    ui.text "Could not read this folder again. These are the files it had." look.colors.quiet
  }
  ui.list 31 { w = ui.FILL, h = ui.FILL, maxh = pane.height, padx = 12, pady = 6 } entries.len (2 * files.rowheight pane.height) { i =>
    files.link pane entries[i] (note entries[i]) ""
  }
}

-- What a person does with the work that a conversation is about.
fn tools pane ref files.Browser, v int = {
  use std.ui
  if pane.editing != files.Browse || !granted v then return
  ui.box { row = true, gap = 6 } {
    if versions.runs v && files.button 60 "Try It" ui.icons.Play false && !versions.job.busy then versions.want v ""
    if files.button 61 "Files" ui.icons.Folder false then files.reveal pane (top v)
    if review.wanted v && files.button 62 "Review Changes..." ui.icons.Checkmark false then review.want 0 v pane.window
  }
}

-- Below the last message: what waits for the person's decision, the last test
-- and the reviews that are not finished.
fn outcome pane ref files.Browser, v int = {
  tests.requests pane v
  tests.latest pane v
  review.unfinished pane v
}

fn spoken v int -> int = {
  let t = thread v
  if t < 0 then 0 else data.count t
}

fn note id int -> buffer 64 byte = {
  let n = node id
  if n.kind == Folder then return buffer 64 byte
  if n.kind == File then return look.words (if n.entry.desktop then "Alias" else info id)
  if n.kind == Talk then {
    let count = spoken n.view
    if count > 1 then return look.num2 count " messages"
    return look.words (if count == 0 then "No messages yet" else "1 message")
  }
  look.words (if all[n.view].closed then "Closed" else if !granted n.view then "No access" else if exact n.view then "Fixed revision" else if all[n.view].source == PERSONAL then "Branch" else if all[n.view].merged then "Finished" else "Review")
}

fn looked id int -> bool = {
  let n = node id
  granted n.view && seen.target.file != 0 && equal seen.target Target { n.view, n.entry.id }
}

-- While a preview is on screen its image has the one preview surface.
fn previewing -> bool = {
  for pane in files.windows {
    if dynamic pane.place.id && looked pane.place.id && seen.drawing && frame.index pane.window >= 0 then return true
  }
  false
}

fn file pane ref files.Browser, id int, w int = {
  use std.ui
  let n = node id
  if !n.entry.desktop then apart.check pane n.view n.entry.id
  let several = apart.several pane n.view n.entry.id
  let own = path (files.target n.entry)
  if iscode n.entry.name && own.len > 0 then ui.box { w = ui.FILL, padx = 20, pady = 8 } {
    versions.runlist pane n.view own
  }
  ui.box { w = ui.FILL, h = ui.FILL, scroll = true } {
    if several then {
      apart.view pane n.entry.id w
      files.rule ()
    } else if looked id then {
      if !seen.drawing then ui.box { w = ui.FILL, pad = 20, gap = 12 } {
        ui.para seen.text[0..seen.shown] look.colors.text
        if seen.size > seen.shown then ui.para "Only the beginning is shown here." look.colors.quiet
      } else {
        let side = ui.min 360 (w - 48)
        let visible = files.pairimage.w > 0 && std.scene.store.resourceof 0 files.pairimage.name >= 0
        ui.box { w = ui.FILL, pad = 20, across = ui.Center, color = look.colors.well } {
          ui.box { w = side + 8, h = side + 8, pad = 4, color = look.colors.window, border = 0.5, bordercolor = look.colors.outline, along = ui.Center, across = ui.Center } {
            if visible then ui.image.region files.pairimage 0 0 512 512 side side else files.largeicon ui.icons.File
          }
        }
      }
      files.rule ()
    }
    ui.box { w = ui.FILL, padx = 20, pady = 16, gap = 4 } {
      files.property "Version" all[n.view].name
      files.property "File" (look.num "" n.entry.id)
      if n.entry.desktop then {
        let original = place Target { n.view, n.entry.target }
        if original != 0 then files.property "Alias of" (node original).entry.name else files.property "Alias of" "Another file in this version"
      }
      files.property "Status" (info id)
    }
    ui.box { w = ui.FILL, padx = 20, gap = 8 } {
      ui.para (state n.view) look.colors.quiet
      if !several then launch.refusal pane.window
      if launch.owner == pane.window && equal launch.edited (files.target n.entry) then ui.box { row = true, gap = 8, across = ui.Center } {
        ui.text "Preparing..." look.colors.quiet
        if files.button 62 "Cancel" ui.icons.Cross false then launch.cancel ()
      }
    }
  }
}

-- Saves made apart have no one revision until somebody saves again.
fn footer pane ref files.Browser = {
  use std.ui
  let id = pane.place.id
  let n = node id
  if n.kind == Talk then return work.reply pane
  ui.box { row = true, w = ui.FILL, h = 48, padx = 12, gap = 6, across = ui.Center, color = look.colors.chrome } {
    use std.ui.icons
    if !leaf id && n.kind != Project && n.state != data.Asked && (n.state == data.Refused || exact n.view || projects.find (filesystem n.view) < 0) then {
      if files.button 50 "Refresh" icons.Reload false then refresh id
    }
    if n.kind == State then versions.button n.view
    if n.kind == File && versions.runs n.view && iscode n.entry.name then {
      let own = path (files.target n.entry)
      if own.len > 0 && own.len <= 125 && files.button 60 "Try It" icons.Play false && !versions.job.busy then versions.wantfile n.view own
    }
    if n.kind == State && all[n.view].source != PERSONAL then review.footer pane n.view else if n.kind == State && granted n.view && !projects.busy n.view then {
      if all[n.view].selector.branch == std.fs.MAIN && files.button 58 "New Conversation..." icons.Talk true then files.edit pane files.NewTalk ""
      if !exact n.view && review.wanted n.view && files.button 57 "Review Changes..." icons.Checkmark true then review.want 0 n.view pane.window
      if files.button 53 "New Branch..." icons.Branch false then files.edit pane files.NewBranch ""
      if !exact n.view then {
        if look.button 54 "Rename..." false then files.edit pane files.RenameBranch all[n.view].name
        if all[n.view].selector.branch != std.fs.MAIN && look.button 55 "Close..." false then files.edit pane files.CloseBranch ""
      }
    }
    if n.kind == Project then {
      if granted n.view && !projects.busy n.view && files.button 58 "New Conversation..." icons.Talk true then files.edit pane files.NewTalk ""
      if files.button 51 "Open Link..." icons.Globe false then files.edit pane files.OpenLink ""
    }
    ui.rect { w = ui.FILL }
    if n.kind == File && n.listing != Gone && granted n.view then {
      if !exact n.view && files.button 52 "Copy Branch Link" icons.Copy false then {
        let _ = clip.publish (links.text all[n.view].selector n.entry.id)
      }
      let shown = if exact n.view then all[n.view].selector.revision else all[n.view].revision
      if !all[n.view].apart && !std.ap.equal shown (arr 32 byte) && files.button 56 "Copy Revision Link" icons.Copy false then {
        let _ = clip.publish (links.text { filesystem = filesystem n.view, revision = shown } n.entry.id)
      }
    }
    if n.kind == File && opens id then {
      if files.button 7 (if exact n.view then "Preview" else "Open") icons.Window true then files.activate pane
    }
  }
}

-- After an open or a save, read a folder again when it is next shown.
fn stale = {
  for i in 0..nodes.len {
    if nodes[i].kind != Project && !leaf (key i) && nodes[i].state == data.Filled then nodes[i].state = data.Unasked
  }
}

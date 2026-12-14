-- Home's views read these tables. The gateway fills them asynchronously through
-- real.g, and sample.g supplies them on an isolated boot. Home persists thread
-- conversations in its own roots (docs/home.md 6).

-- Every text of a table is a buffer 64 byte, a name, a hash, a label or
-- a short line, a buffer 128 byte, a full name, or a buffer 512 byte: a
-- comment, a definition's body; a thread's summary is a buffer 256 byte,
-- and a message's text is a part of texts.

-- Whether the tables come from the gateway (sys.home.real) rather than
-- the sample.
global live bool = false

-- A root-supplied Home link has inspection and Source, without cell
-- management. The gateway enforces this independently of the UI.
global inspectonly bool

-- What a part of the tables is while it comes from the gateway: not asked
-- for yet, asked for, filled, or refused (its answer said why).
type LoadState = enum#u32 Unasked#0 | Asked#1 | Filled#2 | Refused#3

-- ---- Instances ----

type Machine = rec name buffer 64 byte, here bool

-- A cell's state: runnable or running, ended, waiting for a message, or
-- paused (cell/sys.h, "Pausing a cell").
type CellState = enum#u32 Running#0 | Stopped#1 | Idle#2 | Paused#3

-- Whether a cell shows on a display: NoScreen, a client or holder of one
-- that does not hold it now (ScreenClient), or the holder (HoldsScreen).
type ScreenState = enum#u32 NoScreen#0 | ScreenClient#1 | HoldsScreen#2

-- A root role cannot be paused or stopped. An action names the cell's
-- incarnation so a reused slot cannot receive it. Home itself has no embedded picture.
-- Its program's share of memory: the cell whose share it is charged to,
-- its own or its spawner's, what that share holds and its limit, in bytes.
type Cell = rec
  id int,
  incarnation u64,
  share int,
  held int,
  limit int,
  label buffer 64 byte,
  parent int,
  machine int,
  state CellState,
  screen ScreenState,
  follows buffer 64 byte,
  program buffer 128 byte,
  named bool,
  client bool,
  role bool,
  home bool

const NOPARENT int = -1

global machines arr 4 Machine = arr 4 Machine
global nmachines int = 0
global cells arr 64 Cell = arr 64 Cell
global ncells int = 0
global cellsstate LoadState = Unasked

-- The machines and their cells, asked for, and asked again when an ask
-- the queue of requests had no room for is owed (cellsowed).
fn wantcells = {
  if !live then {
    if nmachines == 0 then sample.instances ()
  } else if (cellsstate == Unasked || cellsowed) && real.ask real.AskCells 0 "" then {
    if cellsstate == Unasked then cellsstate = Asked
    cellsowed = false
  }
}

-- The cells asked for again: after a stop, when Instances is pressed, and
-- when the gateway tells that they changed (sys.home.real, told); owed
-- while the queue has no room, and asked by wantcells once it has.
fn cellsagain = if live && !real.ask real.AskCells 0 "" then cellsowed = true

global cellsowed bool = false

fn cellindex id int -> int = {
  for i in 0..ncells { if cells[i].id == id then return i }
  -1
}

-- ---- A cell's page ----

-- A capability of the cell: its handle, its kind and its rights.
type Capability = rec handle int, kind buffer 64 byte, rights buffer 64 byte

global cellof int = -1
global caps arr 64 Capability = arr 64 Capability
global ncaps int = 0

-- What the last Pause, Resume or Terminate of cell noted was refused for,
-- in a person's words: empty while none.
global noted int = -1

global cellnote buffer 128 byte = buffer 128 byte

-- The page of cell id, asked for: from the gateway its capabilities, at
-- a later description when the queue had no room (capsowed), and the
-- cells again, whose records the list keeps from when a cell last started
-- or ended, so that the memory the page shows is of when it was opened.
fn wantcell id int = {
  if cellof != id then {
    cellof = id
    ncaps = 0
    capsowed = live
    if !live then sample.cellpage id
    cellsagain ()
  }
  if capsowed && real.ask real.AskCaps id "" then capsowed = false
}

global capsowed bool = false

-- ---- Source ----

-- An entry's kind.
type EntryKind = enum#u32 Namespace#0 | Program#1 | Function#2 | Persistent#3 | TypeDef#4

-- List gives the first sentence and source identity. Selecting the entry reads
-- its full comment and body into nodecomment and nodetext.
type Entry = rec
  parent int,
  kind EntryKind,
  listed LoadState,
  name buffer 64 byte,
  sig buffer 64 byte,
  comment buffer 512 byte,
  text buffer 512 byte,
  source buffer 64 byte,
  program buffer 64 byte

-- The root namespace, as an entry's parent.
const ROOT int = -1

global entries arr 1024 Entry = arr 1024 Entry
global nentries int = 0

-- Whether the root's entries are in the table, and what was said when
-- they could not be: the graph is empty, or there is no source cell.
global rootlisted LoadState = Unasked

global rootproblem buffer 512 byte = buffer 512 byte

-- The entries under namespace entry parent (-1, the root), asked for,
-- and marked asked once the queue of requests took the ask, so that one
-- it had no room for is asked at a later description.
fn wantcolumn parent int = {
  if !live then {
    if nentries == 0 then sample.source ()
  } else if parent == ROOT then {
    if rootlisted == Unasked && real.ask real.AskList 0 "" then rootlisted = Asked
  } else if parent >= 0 && parent < nentries && entries[parent].listed == Unasked then {
    let full = fullname parent
    if real.ask real.AskList 0 full then entries[parent].listed = Asked
  }
}

-- Whether the entries under namespace entry parent are in the table, or
-- will not be.
fn listed parent int -> bool = {
  if !live then return true
  let state = if parent == ROOT then rootlisted else if parent >= 0 && parent < nentries then entries[parent].listed else Refused
  state == Filled || state == Refused
}

-- Where the entries were read: a ref, the current thread's or main
-- (readat), the requests' where.
global listedat buffer 64 byte = buffer 64 byte

-- The source graph asked for again from its root, at where: the table
-- emptied, and the program list owed to the source browser and cell pages.
fn sourceagain where str = if live then {
  nentries = 0
  rootlisted = Unasked
  nodeof = -1
  listedat = buffer 64 byte
  add (ref listedat) where
  programs = buffer PROGRAM_BYTES byte
  mainrequest = mainrequest + 1
  mainsowed = true
}

-- Distinguish two reads of the same ref when its head changes in flight.
global mainrequest int = 0

global mainsowed bool = false

-- Ordinary names keep their 8192 bytes. The eight installed spellings in
-- real.bootprogram take 98 more including one line ending per name.
const ORDINARY_PROGRAM_BYTES int = 8192

const PROGRAM_BYTES int = ORDINARY_PROGRAM_BYTES + 98

-- The namespaces that hold a function main, each a program, by their
-- full names a line each, as find main said at the ref read
-- (real.readmains): their entries are Program, shown with the cell's icon.
global programs buffer PROGRAM_BYTES byte = buffer PROGRAM_BYTES byte

fn isprogram full str -> bool = {
  var s = 0
  while s < programs.len {
    var e = s
    while e < programs.len && programs[e] != 10 { e = e + 1 }
    if same programs[s..e] full then return true
    s = e + 1
  }
  false
}

-- Namespace full a program: kept, and its entry Program when it is in the
-- table.
fn addprogram full str = {
  if full.len == 0 || programs.len + full.len + 1 > PROGRAM_BYTES then return
  for c in full { push programs c }
  push programs 10
  let q = find full
  if q >= 0 && entries[q].kind == Namespace then entries[q].kind = Program
}

-- The entry a full name names, "AnneOS.TextEdit.main", or -1.
fn find full str -> int = {
  var parent = -1
  var s = 0
  while s < full.len {
    var e = s
    while e < full.len && full[e] != 46 { e = e + 1 }
    let q = child parent full[s..e]
    if q < 0 then return -1
    parent = q
    s = e + 1
  }
  parent
}

-- The entry named name under parent, or -1.
fn child parent int, name str -> int = {
  for i in 0..nentries { if entries[i].parent == parent && same entries[i].name name then return i }
  -1
}

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- The full name of entry i, its namespaces' names and its own with "."
-- between.
fn fullname i int -> buffer 128 byte = {
  var chain = arr 8 int
  var n = 0
  var q = i
  while q >= 0 && n < 8 {
    chain[n] = q
    n = n + 1
    q = entries[q].parent
  }
  var t = buffer 128 byte
  var k = n - 1
  while k >= 0 {
    if k != n - 1 then add128 (ref t) "."
    add128 (ref t) entries[chain[k]].name
    k = k - 1
  }
  t
}

-- s added to t, as much as it holds.
fn add t ref buffer 64 byte, s str = { for c in s { if t.len < 64 then push t c } }

fn add128 t ref buffer 128 byte, s str = { for c in s { if t.len < 128 then push t c } }

-- A node's edges: a reference from it or to it, the other end's kind and
-- full name.
type Direction = enum#u32 RefersTo#0 | ReferredBy#1

type Ref = rec dir Direction, kind EntryKind, name buffer 128 byte

global nodeof int = -1
global nodecomment buffer 512 byte = buffer 512 byte
global nodetext buffer 16384 byte = buffer 16384 byte

-- How many times the node's text was begun anew: with its length and
-- the count of its references, what the page's code is kept by
-- (source.nodepage).
global nodeserial int = 0

global refs arr 64 Ref = arr 64 Ref
global nrefs int = 0

-- Read the selected node and its edges. real.fitto requests its text at the
-- available width. Requests refused by a full queue are retried while visible.
fn wantnode i int = {
  if nodeof != i then {
    nodeof = i
    source.committed = Unasked
    source.shareable = false
    nrefs = 0
    nodecomment = buffer 512 byte
    nodetext = buffer 16384 byte
    nodeserial = nodeserial + 1
    owesfind = false
    oweshash = false
    if !live then {
      for c in entries[i].comment { push nodecomment c }
      for c in entries[i].text { push nodetext c }
      sample.node i
    } else if entries[i].kind != Namespace && entries[i].kind != Program then {
      real.askedat = 0
      owesfind = true
      oweshash = entries[i].kind == Function && entries[i].program.len == 0
    }
  }
  if owesfind && real.offer real.AskFind 0 (fullname i) listedat "" then owesfind = false
  if oweshash && real.offer real.AskHash 0 (fullname i) listedat "" then oweshash = false
}

global owesfind bool = false
global oweshash bool = false

-- ---- Threads ----

-- A thread's state: a branch that is no conversation (main, stable), open,
-- landed on main, or discarded.
type ThreadState = enum#u32 Branch#0 | Open#1 | Landed#2 | Discarded#3

-- A thread as Home keeps it: its name, its summary, its state and the
-- branch it started from. Its number is its index, and the ref an agent
-- commits its changes to is named from it (refname).
type Thread = rec
  name buffer 64 byte,
  summary buffer 256 byte,
  state ThreadState,
  origin buffer 64 byte

-- What the panel and the pages show of a thread beside what is kept,
-- which only the sample knows: when it last moved, as text (for a landed
-- one, when it landed), the hash of its source, whether it checks and,
-- for main, how many commits stable is behind it.
type Shown = rec
  time buffer 64 byte,
  source buffer 64 byte,
  checks buffer 64 byte,
  behind int

-- Who wrote a message: a person, an agent, a note of the system's, or an
-- agent's card that asks before an action on cell (Reload at main). A
-- person's message waits until an agent's follows it in its thread, which
-- the conversation says under it (sys.home.panel). The numbers are kept
-- in the store of threads; 1 is none of them.
type MessageAuthor = enum#u32 Person#0 | Agent#2 | Note#3 | Card#4

-- A message: its thread, who wrote it, the cell of a card, the author's
-- name and its text, texts[offset..offset + len].
type Message = rec
  thread int,
  who MessageAuthor,
  cell int,
  author buffer 32 byte,
  offset int,
  len int

const MAIN int = 0
const STABLE int = 1

-- Each of the four persistent buffers commits only its dirty pages. Messages
-- are append-only. Refuse an insertion that would exceed any limit before
-- changing the store. The sample uses the same buffers without committing.
const THREADS_MAX int = 64

const MESSAGES_MAX int = 4096
const TEXT_MAX int = 4194304

persist threads buffer Thread
persist messages buffer Message
persist texts buffer byte

-- main's log: the threads that landed on it, oldest first.
persist landed buffer int

global shown arr THREADS_MAX Shown = arr THREADS_MAX Shown

-- Why the last message was not kept, a line the panel shows: empty for
-- none.
global refusal buffer 128 byte = buffer 128 byte

-- A change of a thread's to source: the entry's full name, its kind (None
-- when the answer did not say it: changekind), and the lines added and
-- removed, or new, or deleted. From the graph only whether it is new,
-- deleted or changed, the lines added and removed both 0.
type Change = rec
  thread int,
  kind opt EntryKind,
  name buffer 128 byte,
  added int,
  removed int,
  new bool,
  gone bool

const CHANGES_MAX int = 256

-- The name a change of the root namespace is listed under: no full name,
-- since the root's is empty, and no link.
const ROOTNAME str = "the root namespace"

global changes arr CHANGES_MAX Change = arr CHANGES_MAX Change
global nchanges int = 0

-- Whether thread t's changes were asked of the graph (Unasked to Refused)
-- and whether its session is open and its ref exists, which the answers
-- say.
global diffs arr THREADS_MAX LoadState = arr THREADS_MAX LoadState

global hasref arr THREADS_MAX bool = arr THREADS_MAX bool
global hassession arr THREADS_MAX bool = arr THREADS_MAX bool

-- The agent that answers the threads, empty for none: with a gateway the
-- one the agents' side named last (sys.home.answers), without one the
-- sample's, which the panel's header connects and disconnects. Not kept.
global agent buffer 64 byte = buffer 64 byte

-- What the agent does in each thread now, a line, empty for nothing, as
-- the agents' side said it last. Not kept.
global activity arr THREADS_MAX buffer 128 byte = arr THREADS_MAX buffer 128 byte

-- The store as a first start finds it, or as a run without a gateway
-- leaves it: with a gateway main and stable, made once and committed;
-- without one emptied, for the sample to fill, and never committed. The
-- objects are this program's own, written on this machine alone
-- (docs/lang.md 3, "What an object is trusted with"), so what they hold
-- is what save committed.
fn begin = {
  if !live then {
    trim threads
    trim messages
    trim texts
    trim landed
    return
  }
  if threads.len >= 2 then return
  trim threads
  branch "main" "What every cell runs unless it follows something else. Threads land here."
  branch "stable" "What a cell that follows stable runs: main, when it was last promoted."
  save ()
}

fn branch name str, summary str = {
  var th = Thread { state = Branch }
  add (ref th.name) name
  addsummary (ref th.summary) summary
  push threads th
}

-- Every root of the store committed in one transaction, with a gateway.
fn save = if live then { commit threads messages texts landed }

-- The threads, their conversations and their changes, asked for: the
-- sample's without a gateway; with one the store was read at the start.
fn wantthreads = if !live && threads.len == 0 then sample.threads ()

-- Message m's text.
fn text m int -> str = texts[messages[m].offset..messages[m].offset + messages[m].len]

-- How many messages thread t has, and how many of them are a person's
-- after the last of an agent's: those wait.
fn count t int -> int = {
  var n = 0
  for m in 0..messages.len { if messages[m].thread == t then n = n + 1 }
  n
}

-- Older Home stores kept a failed model turn as a note. Its terminal
-- message still settles the turn when Home restores the conversation.
fn answers m int -> bool = {
  let who = messages[m].who
  if who != Note then return who == Agent || who == Card
  if !same messages[m].author "G model" then return false
  let s = text m
  real.starts s "The G model did not answer: " || same s "The G model was not asked: the llm cell's Channel refused the request, full or closed."
}

fn waiting t int -> int = {
  var n = 0
  for m in 0..messages.len {
    if messages[m].thread == t then {
      if messages[m].who == Person then n = n + 1 else if answers m then n = 0
    }
  }
  n
}

-- The ref thread t's changes are committed to: main and stable by their
-- names, a thread by its number, "thread-2" (a ref's name is a to z, 0 to
-- 9 and "-").
fn refname t int -> buffer 64 byte = if t == MAIN then look.words "main" else if t == STABLE then look.words "stable" else look.num "thread-" t

-- The session an agent puts thread t's work into before it commits it to
-- the ref, "thread-2-work", which Home reads while it is open, so that a
-- definition shows the moment it is put; empty for main and stable. A
-- session's name is never a ref's (docs/source.md 6), and this one is
-- the ref's with "-work" after it.
fn sessionname t int -> buffer 64 byte = {
  if t == MAIN || t == STABLE then return buffer 64 byte
  var s = look.num "thread-" t
  add (ref s) "-work"
  s
}

-- Where Home reads the source graph while thread t is current: its
-- session while one is open, else its ref once its changes said the ref
-- exists, else main.
fn readat t int -> buffer 64 byte = {
  if !live || t == MAIN || t >= threads.len then return look.words "main"
  if hassession[t] then return sessionname t
  if hasref[t] then return refname t
  look.words "main"
}

-- Thread t's changes, asked of the graph when they were not, or asked
-- again (rediff): what differs between main and its session, or, when no
-- session of its is open, its ref (sys.home.real, diffed).
fn wantchanges t int = if live && t != MAIN && t >= 0 && t < threads.len && diffs[t] == Unasked then {
  let w = if t == STABLE then refname t else sessionname t
  if real.offer real.AskDiff t "" "main" w then diffs[t] = Asked
}

fn rediff t int = if t >= 0 && t < THREADS_MAX then {
  diffs[t] = Unasked
  compared[t] = Unasked
}

-- Whether thread t's session was compared with its ref (Unasked to
-- Refused), and whether it holds edits the ref does not: what the page
-- shows while the session is open is the session, and what Merge lands
-- is what was committed to the ref, so Merge is offered only when the two
-- are one (landable). An answer for a comparison asked before the graph
-- last changed, which rediff made Unasked, is dropped (sys.home.real,
-- compared).
global compared arr THREADS_MAX LoadState = arr THREADS_MAX LoadState

global uncommitted arr THREADS_MAX bool = arr THREADS_MAX bool

-- Thread t's session compared with its ref, once its changes are in the
-- table and say that the session is open: the page of the thread asks.
fn wantcompared t int = if live && t > STABLE && t < threads.len && diffs[t] == Filled && hassession[t] && compared[t] == Unasked then {
  if real.offer real.AskCompare t "" (refname t) (sessionname t) then compared[t] = Asked
}

-- Whether Merge lands what thread t's page shows as its changes: always
-- on the sample; with a gateway, when the changes are its ref's, no
-- session being open, or its session holds nothing its ref does not.
fn landable t int -> bool = !live || diffs[t] == Filled && (!hassession[t] || compared[t] == Filled && !uncommitted[t])

-- The source graph changed at where, a ref or a session, or somewhere
-- when where is empty, as the gateway told (sys.home.real, told): the
-- changes of every thread it may touch asked again, and the source shown
-- read again once where it is read is known (settle). A second place
-- told before the first was settled is "somewhere": one name is kept,
-- and the first must not be lost for the second.
fn touched where str = {
  for t in 0..threads.len {
    if where.len == 0 || same where "main" || same where (refname t) || same where (sessionname t) then rediff t
  }
  let other = stale && !same stalewhere where
  stalewhere = buffer 64 byte
  if !other then add (ref stalewhere) where
  stale = true
  std.ui.again ()
}

-- Whether the graph changed since what is shown was read, and where.
global stale bool = false

global stalewhere buffer 64 byte = buffer 64 byte

-- Whether the source shown while thread t is current is to be read again
-- now: the graph changed where it is read, or somewhere, and thread t's
-- changes, asked again, came back, so that where it is read is known.
fn settle t int -> bool = {
  if !stale then return false
  wantchanges t
  if t < THREADS_MAX && diffs[t] == Asked then return false
  stale = false
  stalewhere.len == 0 || same stalewhere listedat || same stalewhere (readat t) || same stalewhere (refname t)
}

-- Whether cell c runs thread t's source: it follows the thread by its
-- name, as the sample's cells do, or was run at its ref or its session,
-- which is what a run started from Home or by an agent follows.
fn runs c int, t int -> bool = same cells[c].follows threads[t].name || same cells[c].follows (refname t) || t != MAIN && t != STABLE && same cells[c].follows (sessionname t)

-- How many changes thread t has.
fn changecount t int -> int = {
  var n = 0
  for i in 0..nchanges { if changes[i].thread == t then n = n + 1 }
  n
}

-- Thread t's changes taken out of the table, for a fresh answer.
fn dropchanges t int = {
  var w = 0
  for i in 0..nchanges {
    if changes[i].thread != t then {
      changes[w] = changes[i]
      w = w + 1
    }
  }
  nchanges = w
}

-- A change of thread t put into the table, unless it is full.
fn change t int, kind opt EntryKind, name str, added int, removed int, new bool, gone bool = {
  if nchanges == CHANGES_MAX then return
  changes[nchanges] = Change { thread = t, kind = kind, added = added, removed = removed, new = new, gone = gone }
  add128 (ref changes[nchanges].name) name
  nchanges = nchanges + 1
}

-- The kind of change c's entry: the change's, else the table's when it
-- holds the entry, else a function's.
fn changekind c int -> EntryKind = {
  if let kind = changes[c].kind then return kind
  let q = find changes[c].name
  if q >= 0 then entries[q].kind else Function
}

-- Whether entry i, or an entry under it, is changed in thread t.
fn changed t int, i int -> bool = {
  for c in 0..nchanges { if changes[c].thread == t && within changes[c].name i then return true }
  false
}

-- Whether a full name names entry e or an entry under it, by the name
-- alone, so that what is under a namespace not listed yet counts.
fn within full str, e int -> bool = {
  let ns = fullname e
  if full.len < ns.len || !same full[0..ns.len] ns then return false
  full.len == ns.len || full[ns.len] == 46
}

-- ---- Actions ----

-- Whether thread t is concluded: landed on main, or discarded and kept to
-- be read. The agent service answers open threads alone (docs/home.md
-- 3), so a concluded one takes no person's message: the panel shows no
-- composer there, and say refuses one.
fn concluded t int -> bool = threads[t].state == Landed || threads[t].state == Discarded

-- A message from a person on thread t, which waits for an agent: about,
-- what the composer's chip named when there was one, then the words,
-- kept as one text. On a branch it starts a thread named from the words,
-- from that branch: the thread's index, or -1 when the store has no room
-- for it or the thread is concluded, which refusal says.
fn say t int, text str, about str -> int = {
  refusal = buffer 128 byte
  if concluded t then {
    add128 (ref refusal) "Not kept: this thread is concluded, and no agent answers it."
    return -1
  }
  var whole = buffer 512 byte
  addtext (ref whole) about
  addtext (ref whole) text
  var q = t
  if threads[t].state == Branch then {
    if threads.len >= THREADS_MAX then {
      add128 (ref refusal) "Not kept: Home keeps 64 threads, and has them."
      return -1
    }
    if !room 2 (whole.len + 64) then return -1
    q = start text threads[t].name
    if !post q Person 0 "Person" whole then return -1
    var note = buffer 64 byte
    add (ref note) "Started thread from "
    add (ref note) threads[t].name
    if !post q Note 0 "Home" note then return -1
  } else {
    if !post q Person 0 "Person" whole then return -1
  }
  shown[q].time = look.words "Just now"
  save ()
  q
}

-- Whether n more messages of size bytes of text in all fit in the store;
-- when not, refusal says so.
fn room n int, size int -> bool = {
  if messages.len + n <= MESSAGES_MAX && texts.len + size <= TEXT_MAX then return true
  refusal = buffer 128 byte
  add128 (ref refusal) "Not kept: Home's store of threads is full, at 4,096 messages or 4 MiB of text."
  false
}

-- A new open thread named from the first words of text's first line
-- that is not empty, at most 32 UTF-8 bytes, from branch origin. The
-- caller has seen that there is room.
fn start text str, origin str -> int = {
  var a = 0
  while a < text.len && text[a] == 10 { a = a + 1 }
  var b = a
  while b < text.len && text[b] != 10 { b = b + 1 }
  let first = text[a..b]
  var n = first.len
  if n > 32 then {
    n = 32
    while n > 0 && first[n] != 32 { n = n - 1 }
    if n == 0 then {
      n = 32
      while n > 0 && first[n] & 0xC0 == 0x80 { n = n - 1 }
    }
  }
  let t = threads.len
  var th = Thread { state = Open }
  add (ref th.name) first[0..n]
  add (ref th.origin) origin
  push threads th
  shown[t] = Shown { }
  if !live then {
    add (ref shown[t].source) shown[MAIN].source
    add (ref shown[t].checks) "pass"
  }
  diffs[t] = Unasked
  compared[t] = Unasked
  hasref[t] = false
  hassession[t] = false
  t
}

-- A message appended to thread t's conversation, by author: false, and
-- refusal saying why, when the store has no room for it.
fn post t int, who MessageAuthor, cell int, author str, text str -> bool = {
  if !room 1 text.len then return false
  var g = Message { thread = t, who = who, cell = cell, offset = texts.len, len = text.len }
  for c in author { if g.author.len < 32 then push g.author c }
  for c in text { push texts c }
  push messages g
  true
}

-- Message m's text made s, when the store has room for it.
fn retext m int, s str = {
  if !room 0 s.len then return
  messages[m].offset = texts.len
  messages[m].len = s.len
  for c in s { push texts c }
}

fn addtext t ref buffer 512 byte, s str = { for c in s { if t.len < 512 then push t c } }
fn addsummary t ref buffer 256 byte, s str = { for c in s { if t.len < 256 then push t c } }

-- Thread t merged into main: with a gateway the graph's merge is asked
-- for, and the thread lands when it is done (sys.home.real, merged);
-- without one it lands at once.
fn merge t int = if live then {
  let r = refname t
  real.askgraph real.AskMerge t "main" r
} else landing t

-- After merging, compare the ref and work session before archiving. A session
-- with additional edits, or a refused comparison, leaves the thread open.
-- The merge and subsequent queries are separate graph requests.
global landwait arr THREADS_MAX bool = arr THREADS_MAX bool

-- At every description: the landings that wait, each asked for what it
-- still needs and settled when that is in.
fn landings = if live then {
  for t in 0..threads.len {
    if landwait[t] then {
      if threads[t].state != Open then landwait[t] = false else {
        wantchanges t
        wantcompared t
        if diffs[t] == Refused || compared[t] == Refused then landwait[t] = false else if diffs[t] == Filled && (!hassession[t] || compared[t] == Filled) then {
          landwait[t] = false
          if !hassession[t] || !uncommitted[t] then landing t
        }
      }
    }
  }
}

-- Thread t's changes landed on main: the thread archived as landed, last
-- in main's log, stable a commit further behind, and the cells that
-- followed it following main.
fn landing t int = {
  push landed t
  activity[t] = buffer 128 byte
  threads[t].state = Landed
  llm.closed t
  shown[t].time = look.words "Just now"
  shown[MAIN].behind = shown[MAIN].behind + 1
  follow threads[t].name "main"
  save ()
}

-- Thread t discarded: archived with its changes, which landed nowhere.
-- Its ref stays in the graph: nothing deletes a ref yet.
fn discard t int = {
  activity[t] = buffer 128 byte
  threads[t].state = Discarded
  llm.closed t
  follow threads[t].name "main"
  save ()
}

-- The cells that followed a thread now follow to.
fn follow origin str, to str = {
  for i in 0..ncells {
    if same cells[i].follows origin then {
      cells[i].follows = buffer 64 byte
      add (ref cells[i].follows) to
    }
  }
}

-- stable moved to main: with a gateway main merged into stable, as a
-- thread into main.
fn promote = if live then real.askgraph real.AskMerge STABLE "stable" "main" else {
  shown[STABLE].source = shown[MAIN].source
  shown[STABLE].time = look.words "Just now"
  shown[MAIN].behind = 0
}

-- What the last Merge or Promote that failed said, a line on the page:
-- empty for none.
global mergenote buffer 128 byte = buffer 128 byte

-- Cell id restarted, keeping its data; at main when atmain is set.
fn reload id int, atmain bool = {
  let i = cellindex id
  if i < 0 then return
  if atmain then {
    cells[i].follows = buffer 64 byte
    add (ref cells[i].follows) "main"
  }
  cellof = -1
}

-- Cell actions remain pending through DONE until the updated cells record
-- arrives. Refusal sets cellnote. The sample updates its table directly.
type CellAction = enum#u32 NoAction#0 | Pausing#1 | Resuming#2 | Ending#3

global acting int = -1
global action CellAction = NoAction
global actout bool = false

-- The cell a Terminate or a Stop ended: its page, once its row is gone,
-- goes back to where it came from (sys.home.cell, view).
global ended int = -1

-- The cells init refused a pause, a resume or a stop of as a role: no
-- record tells the gateway, the source cell or the GPU's cell apart, so
-- the refusal does, and their pages offer neither again.
global roles arr 16 int = arr 16 int

global nroles int = 0

fn isrole id int -> bool = {
  for i in 0..nroles { if roles[i] == id then return true }
  false
}

fn pause id int = act id Pausing
fn resume id int = act id Resuming

-- Cell id ended, and the cells under it: its rows gone. From the gateway
-- the rows go when the cells are asked again after the stop.
fn stop id int = act id Ending

-- What is asked of cell id: of the gateway through the queue, for the
-- incarnation its row has, the request out once the queue has taken it,
-- so that a full queue leaves nothing out and the card as it was; on the
-- sample, its table changed. A cell with no row is asked nothing.
fn act id int, what CellAction = {
  noted = -1
  cellnote = buffer 128 byte
  let i = cellindex id
  if i < 0 then return
  if live then {
    if !real.queuecell (if what == Pausing then real.AskPause else if what == Resuming then real.AskResume else real.AskStop) id cells[i].incarnation then return
    acting = id
    action = what
    actout = true
    return
  }
  if cells[i].role then {
    refused id true
    return
  }
  if what == Pausing then cells[i].state = Paused else if what == Resuming then cells[i].state = Running else remove id
}

-- What a pause, a resume or a stop of cell id came to (sys.home.real): a
-- refusal, said in a person's words, role when init refused it as a role
-- of the root; or done, and the cells asked again, whose record ends the
-- request.
fn refused id int, role bool = {
  if acting == id then acting = -1
  noted = id
  cellnote = buffer 128 byte
  let i = cellindex id
  if i >= 0 then add128 (ref cellnote) cells[i].label else add128 (ref cellnote) "The cell"
  if role then {
    add128 (ref cellnote) " is part of Garden itself and stops only with the instance."
    if !isrole id && nroles < 16 then {
      roles[nroles] = id
      nroles = nroles + 1
    }
    if i >= 0 then cells[i].role = true
  } else add128 (ref cellnote) " is not running."
}

fn acted id int = {
  if acting == id then actout = false
  if acting == id && action == Ending then ended = id
  cellsagain ()
}

-- The sample's cell id and the cells under it, their rows gone.
fn remove id int = {
  ended = id
  var gone = arr 64 int
  var n = 1
  gone[0] = id
  var k = 0
  while k < n {
    for i in 0..ncells {
      if cells[i].parent == gone[k] && n < 64 then {
        gone[n] = cells[i].id
        n = n + 1
      }
    }
    k = k + 1
  }
  var w = 0
  for i in 0..ncells {
    var keep = true
    for g in 0..n { if cells[i].id == gone[g] then keep = false }
    if keep then {
      cells[w] = cells[i]
      w = w + 1
    }
  }
  ncells = w
  cellof = -1
}

-- The card of message m answered: yes acts on its cell, at main; either
-- way the card becomes a note of what was done.
fn answer m int, yes bool = {
  let i = cellindex messages[m].cell
  messages[m].who = Note
  var t = buffer 512 byte
  if yes && i >= 0 then {
    reload messages[m].cell true
    addtext (ref t) "Reloaded "
    addtext (ref t) cells[i].label
    addtext (ref t) " at main"
  } else addtext (ref t) "Not now"
  retext m t
}

-- One outstanding Run builds on the Mac and starts a compositor client.
-- Track the gateway id through build and launch. Show service refusals and
-- compiler diagnostics on the program's page (docs/home.md 7).
type RunState = enum#u32 RunIdle#0 | RunAsked#1 | RunBuilding#2 | RunFailed#3 | RunNoService#4 | RunBusy#5

global runstate RunState = RunIdle
global runprogram buffer 128 byte = buffer 128 byte
global runwhere buffer 64 byte = buffer 64 byte
global runid int = 0
global runtext buffer 4096 byte = buffer 4096 byte

-- Program full, "tests.clicker.main", run at where. A name the request
-- has no room for (std.gateway.run) is not asked for: the queue would offer
-- it to the gateway for ever.
fn run full str, where str = {
  runprogram = buffer 128 byte
  add128 (ref runprogram) full
  runwhere = buffer 64 byte
  add (ref runwhere) where
  runtext = buffer 4096 byte
  if !live then {
    runstate = RunNoService
    return
  }
  if full.len >= 128 then {
    runstate = RunFailed
    for c in "The program's name is longer than a request to run it holds, 127 bytes." {
      push runtext c
    }
    return
  }
  runstate = RunAsked
  if !real.queue real.AskRun 0 full where "" then runstate = RunIdle
}

-- How far the run of program full is: RunIdle when the last run was of
-- another program.
fn runof full str -> RunState = if same runprogram full then runstate else RunIdle

-- Whether a run is asked or being built, of any program: no other is
-- asked for meanwhile.
fn runout -> bool = runstate == RunAsked || runstate == RunBuilding

-- What became of run id, as the gateway told (sys.home.real, ran): started
-- as cell, and the cells asked again, which brings its row, and with it
-- its page and the keys (fresh); failed, its lines kept; no service.
fn ran id int, status u32, cell int, inc u64, text str = {
  if id != runid || runstate != RunBuilding then return
  std.ui.again ()
  if status == u32 std.gateway.RunStarted then {
    runstate = RunIdle
    runcell = cell
    runinc = inc
    cellsagain ()
  } else if status == u32 std.gateway.RunFailed then {
    runstate = RunFailed
    for c in text { if runtext.len < 4096 then push runtext c }
  } else runstate = RunNoService
}

-- The cell the last run Home asked for started as, until the cells'
-- record after it came: -1 for none.
global runcell int = -1

global runinc u64

-- Select newly arrived compositor clients, skipping the initial snapshot. A
-- client started by Home's Run also gets the keys (real.arrived).
global showcell int = -1

global showinc u64
global givekeys bool = false

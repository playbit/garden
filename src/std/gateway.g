-- Home's scene, gateway, account, vault, llm and clipboard channels.
-- A request sends one record. Its ordered reply ends in MsgDone or MsgError
-- (ping replies with MsgPong). Read both channels in the same select.
-- Before consuming an answer, handle incoming thread requests (asked) and
-- notifications (told). See docs/home.md 6, cell/agent.h and cell/source.h.

-- The ends a home holds, from open.
type Home = rec
  out wchan scene.Msg,
  inbox rchan scene.Msg,
  gateway opt Gateway,
  account opt Gateway,
  vault opt Gateway,
  llm opt Gateway,
  clipboard opt clipboard.Link

-- The Channel to the gateway.
type Gateway = rec out wchan scene.Msg, inbox rchan scene.Msg

-- A boot message, struct sys_boot_message, as a home's grants arrive: a
-- Channel's end in CLIENT's two slots, send and recv.
type Boot = rec
  kind u32,
  cell u32,
  code int,
  flags u32,
  incarnation u32,
  path arr 232 byte,
  control opt rchan scene.host.Boot,
  ready opt wchan scene.host.Boot,
  memory opt cap Memory,
  send opt wchan scene.Msg,
  recv opt rchan scene.Msg,
  gpusend opt wchan arr byte,
  gpurecv opt rchan arr byte,
  grantpad arr 16 byte

fn open -> opt Home = {
  let _, boot = endpoint Boot
  select {
    recv boot message => if let m = message then {
      var first = m
      return remote boot first
    }
    default => { }
  }
  None
}

fn remote boot rchan Boot, first ref Boot -> opt Home = {
  var second = try recv boot
  var home = try ends first second
  if optionalgrants boot home then Some home else None
}

-- Init queues the optional account, vault, llm and clipboard grants
-- before starting either Home. The vault's is its control Channel, whose
-- packets are encoded std.vault records (SYS_BOOT_CLIENT_VAULT). The llm
-- cell's carries cell/llm.h's records, one a packet (SYS_BOOT_CLIENT_LLM).
fn optionalgrants boot rchan Boot, home ref Home -> bool = {
  for _ in 0..4 {
    select {
      recv boot message => if let next = message then {
        var grant = next
        if grant.kind != u32 sys.BootClient then return false
        match grant.flags {
          0x80000000 => {
            if let tx = grant.gpusend then if let rx = grant.gpurecv then home.clipboard = Some clipboard.Link { out = tx, inbox = rx }
          }
          0x40000000 => {
            if let tx = grant.send then if let rx = grant.recv then home.vault = Some Gateway { out = tx, inbox = rx }
          }
          0x10000000 => {
            if let tx = grant.send then if let rx = grant.recv then home.llm = Some Gateway { out = tx, inbox = rx }
          }
          _ => if let tx = grant.send then if let rx = grant.recv then home.account = Some Gateway { out = tx, inbox = rx }
        }
      } else break
      default => break
    }
  }
  true
}

-- The home's ends from its first boot message and the second, which init
-- sent with it before the home started.
fn ends first ref Boot, second ref Boot -> opt Home = {
  if first.kind != u32 sys.BootClient || second.kind != u32 sys.BootClient then panic "gateway: FAILED: a home's boot messages are two CLIENTs (apps/init.c, start_home)\n"
  if let out = first.send then if let inbox = first.recv then {
    var h = Home { out = out, inbox = inbox }
    if let tx = second.send then if let rx = second.recv then h.gateway = Some Gateway { out = tx, inbox = rx }
    return Some h
  }
  panic "gateway: FAILED: the Channel to the compositor\n"
}

-- The records of cell/agent.h: a header, then size bytes.
type Header = rec kind MessageKind, size u32

type MessageKind = enum#u32 MsgPing#1 | MsgStop#4 | MsgCells#5 | MsgCaps#6 | MsgTree#7 | MsgSpaces#9 | MsgStart#11 | MsgBinaries#14 | MsgSource#22 | MsgThreads#23 | MsgThreadRead#24 | MsgThreadSay#25 | MsgThreadSet#26 | MsgRun#27 | MsgPause#30 | MsgResume#31 | MsgLog#36 | MsgLogData#127 | MsgPong#101 | MsgCell#102 | MsgCap#103 | MsgTreeHeader#104 | MsgNode#105 | MsgDone#107 | MsgError#108 | MsgSpace#109 | MsgBinary#110 | MsgPinned#111 | MsgSourceOut#115 | MsgSourceErr#116 | MsgThread#119 | MsgThreadMessage#120 | MsgCellsChanged#121 | MsgSourceChanged#122 | MsgRunOutcome#124 | MsgShareChanged#125 | MsgStarted#126

-- A MsgError's reasons: a type the gateway does not know, a size not the
-- type's, a request the gateway serves the port and not a home, a thread
-- request with no home to answer it.
type ErrorReason = enum#u32 ErrorType#1 | ErrorSize#2 | ErrorHome#3 | ErrorNoHome#4

-- struct agent_done: the request's type and its result.
type Done = rec kind u32, reserved u32, result int

-- struct agent_error: the header as it came and why.
type Error = rec
  kind u32,
  size u32,
  reason ErrorReason,
  reserved u32

-- struct sys_inspect_cell: a slot of Bedrock's table of cells, and the cell
-- that runs there, its incarnation, which a stop, a pause and a resume of
-- what the record showed name, so that Bedrock refuses them for a cell that
-- started in the slot since; and its program's share of memory: the slot
-- whose share the cell is charged to, its own or its spawner's, what that
-- share holds and its limit, in bytes.
type Cell = rec
  index u32,
  state CellState,
  code int,
  exits u64,
  flags u64,
  incarnation u64,
  name arr 192 byte,
  share u32,
  zero u32,
  held u64,
  limit u64

type CellState = enum#u32 Free#0 | Runnable#1 | Waiting#2 | Exited#3 | Paused#4

-- struct sys_inspect_cap: a capability of a cell's.
type Cap = rec
  slot u32,
  kind u32,
  rights u32,
  object u32,
  size u64,
  mapped u64,
  peer int,
  holds u32,
  loan u32

-- struct sys_inspect_space: a space of the store.
type Space = rec
  id arr 2 u64,
  blocks u64,
  generation u64,
  flags u32,
  index u32,
  object u32,
  holds u32,
  owner arr 2 u64

-- struct agent_binary: an entry of the binary cache.
type Binary = rec
  hash arr 32 byte,
  size u64,
  pins u32,
  cells u32

-- struct agent_pin: a pin, its name NUL-terminated.
type Pin = rec hash arr 32 byte, name arr 248 byte

-- The requests whose payload is nothing, a cell, a struct agent_target,
-- a ping's 8 bytes, a struct agent_start, each with its header.
type Ask = rec kind MessageKind, size u32

type AskCell = rec kind MessageKind, size u32, cell u32

type AskTarget = rec
  kind MessageKind,
  size u32,
  cell u32,
  reserved u32,
  incarnation u64

type AskPing = rec kind MessageKind, size u32, n u64

type AskStart = rec
  kind MessageKind,
  size u32,
  hash arr 32 byte,
  flags u32,
  rammib u32,
  label arr 232 byte

const CLIENT u32 = 1

fn ping g ref Gateway, n u64 -> bool = send g.out (encode AskPing { kind = MsgPing, size = 8, n = n })
fn cells g ref Gateway -> bool = send g.out (encode Ask { kind = MsgCells })
fn caps g ref Gateway, cell u32 -> bool = send g.out (encode AskCell { kind = MsgCaps, size = 4, cell = cell })
fn celllog g ref Gateway, cell u32, incarnation u64 -> bool = send g.out (encode AskTarget { kind = MsgLog, size = 16, cell = cell, incarnation = incarnation })
fn spaces g ref Gateway -> bool = send g.out (encode Ask { kind = MsgSpaces })
fn tree g ref Gateway -> bool = send g.out (encode Ask { kind = MsgTree })
fn binaries g ref Gateway -> bool = send g.out (encode Ask { kind = MsgBinaries })
fn stop g ref Gateway, cell u32, incarnation u64 -> bool = send g.out (encode AskTarget { kind = MsgStop, size = 16, cell = cell, incarnation = incarnation })
fn pause g ref Gateway, cell u32, incarnation u64 -> bool = send g.out (encode AskTarget { kind = MsgPause, size = 16, cell = cell, incarnation = incarnation })
fn resume g ref Gateway, cell u32, incarnation u64 -> bool = send g.out (encode AskTarget { kind = MsgResume, size = 16, cell = cell, incarnation = incarnation })

-- INIT_E_ROLE (cell/init.h), as a MsgStop's, a MsgPause's or a MsgResume's MsgDone:
-- the cell is a role of the root, the compositor, the gateway, the
-- replicator, the GPU's cell, the source cell or the home, or init, which
-- init neither stops nor pauses.
const ROLE int = -34

-- A start of the cached binary hash under label, below 232 bytes with no
-- '#', a client of the compositor when client is true.
fn start g ref Gateway, hash arr 32 byte, label str, client bool -> bool = {
  var a = AskStart { kind = MsgStart, size = 272, hash = hash }
  if client then a.flags = CLIENT
  if label.len >= 232 then return false
  for i in 0..label.len { a.label[i] = label[i] }
  send g.out (encode a)
}

-- Home's targeted START. Init supplies the original label and launch
-- options only while this exact incarnation is still running.
type AskRestart = rec
  kind MessageKind,
  size u32,
  hash arr 32 byte,
  cell u64,
  incarnation u64,
  link arr 1376 byte

fn restart g ref Gateway, program str, where str, runtime str, cell u64, incarnation u64 -> bool = {
  var a = AskSource { kind = MsgSource, op = SourceBuild, flags = SOURCE_LINK }
  if !address (ref a) "" where program runtime then return false
  let b = encode a
  var q = AskRestart { kind = MsgStart, size = 48 + 1376, cell = cell, incarnation = incarnation }
  for i in 0..1376 { q.link[i] = b[8 + i] }
  send g.out (encode q)
}

-- struct source_request (cell/source.h), with its header and room for a
-- text after it: what one message holds.
type AskSource = rec
  kind MessageKind,
  size u32,
  op SourceOp,
  flags u32,
  text u32,
  columns u32,
  base arr 32 byte,
  session arr 72 byte,
  where arr 72 byte,
  name arr 592 byte,
  other arr 592 byte,
  bytes arr TEXT_MAX byte

const TEXT_MAX int = 2616

-- Ordinary requests may continue after the first TEXT_MAX bytes
-- in additional messages up to this total (src/sys/gateway/home.g).
const LONG_TEXT_MAX int = 65536

-- An edited namespace may fill the Source transfer (SOURCE_TEXT_MAX).
const NAMESPACE_MAX int = 1047200

-- The source graph's operations, a request's kind, and its flags
-- (cell/source.h), which say which fields each uses.
type SourceOp = enum#u32 SourceOpen#1 | SourceSessions#2 | SourceAbort#3 | SourcePut#4 | SourceReplaceAll#5 | SourceDelete#6 | SourceMove#7 | SourcePlace#8 | SourceImport#9 | SourceCommit#10 | SourceMerge#11 | SourceConflicts#12 | SourceShow#13 | SourceList#14 | SourceFind#15 | SourceCheck#16 | SourceHash#17 | SourceLog#18 | SourceDiff#19 | SourceApps#21 | SourcePublish#22 | SourceAdd#23 | SourceStatus#24 | SourcePreview#28 | SourceInstalled#29 | SourceBuild#30 | SourceOnDemand#33

const SOURCE_AFTER u32 = 1
const SOURCE_SESSION u32 = 4
const SOURCE_NAMESPACE u32 = 128
const SOURCE_RESUME u32 = 4096
const SOURCE_IF_ROOT u32 = 16
const SOURCE_RUNTIME u32 = 1024
const SOURCE_LINK u32 = 2048
const SOURCE_IF_SESSION u32 = 64
const SOURCE_CHANGED int = 5

-- An operation on the source graph, its fields as cell/source.h says
-- each kind uses them, those it does not use empty: false for a word or
-- a text too long for its field. An import's base is not one of them:
-- an import from a home is of files never exported.
fn source g ref Gateway, kind SourceOp, flags u32, session str, where str, name str, other str, text str -> bool = operation g kind flags session where name other text 0

-- source with a SHOW's width, the columns its text is laid out at, 20 to
-- 400, or 0 for the canonical form; 0 for every other kind. A text past
-- TEXT_MAX goes on in the messages after the first, 4000 bytes each.
fn operation g ref Gateway, kind SourceOp, flags u32, session str, where str, name str, other str, text str, columns u32 -> bool = sourceat g kind flags session where name other text columns (arr 32 byte)

fn address a ref AskSource, session str, where str, name str, other str -> bool = {
  if session.len >= 72 || where.len >= 72 || name.len >= 592 || other.len >= 592 then return false
  for i in 0..session.len { a.session[i] = session[i] }
  for i in 0..where.len { a.where[i] = where[i] }
  for i in 0..name.len { a.name[i] = name[i] }
  for i in 0..other.len { a.other[i] = other[i] }
  true
}

-- With SOURCE_IF_SESSION, base is the draft digest from cell/source.h and where its ref.
fn sourceat g ref Gateway, kind SourceOp, flags u32, session str, where str, name str, other str, text str, columns u32, base arr 32 byte -> bool = {
  var a = AskSource { kind = MsgSource, op = kind, flags = flags, text = u32 text.len, columns = columns, base = base }
  if text.len > (if kind == SourceReplaceAll then NAMESPACE_MAX else LONG_TEXT_MAX) || !address (ref a) session where name other then return false
  let first = if text.len < TEXT_MAX then text.len else TEXT_MAX
  for i in 0..first { a.bytes[i] = text[i] }
  a.size = u32 (1376 + text.len)
  let b = encode a
  if !send g.out (copy b[0..8 + 1376 + first]) then return false
  var off = first
  while off < text.len {
    let n = if text.len - off < 4000 then text.len - off else 4000
    if !send g.out (copy text[off..off + n]) then return false
    off = off + n
  }
  true
}

fn list g ref Gateway, where str, namespace str -> bool = source g SourceList 0 "" where namespace "" ""
fn show g ref Gateway, where str, name str -> bool = source g SourceShow 0 "" where name "" ""

-- show laid out for a page of columns, 20 to 400 (docs/lang.md 2, "Reading").
fn showat g ref Gateway, where str, name str, columns u32 -> bool = operation g SourceShow 0 "" where name "" "" columns

fn find g ref Gateway, where str, name str -> bool = source g SourceFind 0 "" where name "" ""
fn log g ref Gateway, where str -> bool = source g SourceLog 0 "" where "" "" ""
fn diff g ref Gateway, where str, other str -> bool = source g SourceDiff 0 "" where "" other ""

-- The record's type, 0 for bytes shorter than a header.
fn kind m str -> u32 = if m.len < 8 then 0 else load u32 m 0

-- The record's payload.
fn payload m str -> str = if m.len < 8 then m[0..0] else m[8..m.len]

fn done m str -> opt Done = if kind m == u32 MsgDone then decode Done (payload m) else None
fn cell m str -> opt Cell = if kind m == u32 MsgCell then decode Cell (payload m) else None
fn fault m str -> opt Error = if kind m == u32 MsgError then decode Error (payload m) else None

-- A cell's name, to its NUL.
fn cellname c Cell -> arr byte = {
  var n = 0
  while n < 192 && c.name[n] != 0 { n = n + 1 }
  copy c.name[0..n]
}

-- Home's threads: the requests the gateway sends on from the agent port,
-- and the home's answers (cell/agent.h).

-- A thread's states, a message's authors, and what a Set changes.
type ThreadState = enum#u32 ThreadBranch#1 | ThreadOpen#2 | ThreadLanded#3 | ThreadDiscarded#4

type Author = enum#u32 AuthorPerson#1 | AuthorAgent#2 | AuthorNote#3 | AuthorCard#4
type ThreadField = enum#u32 ThreadName#1 | ThreadSummary#2 | ThreadAgent#3 | ThreadActivity#4

-- A text of a thread at most, either way: what one message holds beside
-- a MsgThreadMessage's header and fields, 4000 - 8 - 48 (cell/agent.h,
-- AGENT_THREAD_TEXT_MAX).
const THREAD_TEXT_MAX int = 3944

-- struct agent_thread_read: the thread, the first message wanted and how
-- many at most.
type ThreadRead = rec
  thread u32,
  first u32,
  max u32,
  reserved u32

-- struct agent_thread_say: the thread, who, AuthorAgent or AuthorNote, and the
-- author's name, NUL-terminated.
type ThreadSay = rec thread u32, who u32, author arr 32 byte

-- struct agent_thread_set: the thread and which, ThreadName,
-- ThreadSummary, ThreadAgent (the agent that answers the threads, its
-- thread 0) or ThreadActivity (what the agent does in the thread now);
-- the text after it is empty for no agent and no activity.
type ThreadSet = rec thread u32, which u32

-- A thread request, decoded, a Say's and a Set's text beside it.
type Asked = enum Threads | Read q ThreadRead | Say q ThreadSay, text arr byte | Set q ThreadSet, text arr byte

-- The thread request m is: None for a record that is none, or one the
-- gateway would not have sent, which it checked as these do.
fn asked m str -> opt Asked = {
  let k = kind m
  let p = payload m
  if k == u32 MsgThreads && p.len == 0 then return Some Threads
  if k == u32 MsgThreadRead then if let q = decode ThreadRead p then return Some Read { q }
  if k == u32 MsgThreadSay && p.len > 40 && p.len <= 40 + THREAD_TEXT_MAX then if let q = decode ThreadSay p[0..40] then return Some Say { q, copy p[40..p.len] }
  if k == u32 MsgThreadSet && p.len >= 8 && p.len <= 8 + THREAD_TEXT_MAX then if let q = decode ThreadSet p[0..8] then return Some Set { q, copy p[8..p.len] }
  None
}

-- What the gateway tells the home unasked, between the answers to its
-- requests (cell/agent.h, AGENT_CELLS_CHANGED): the cells changed, a cell
-- started through the gateway or one ended; or a source operation of the
-- agent port's wrote the graph at where, a ref or a session, empty when it
-- wrote at more than one before the home took the news; or what became of
-- a run the home asked for (run, below), its id, its RunStatus, the
-- cell it started and the text the Mac said, the build's lines when it
-- failed. Never an answer: a home reads it beside them and asks again for
-- what it shows.
--   told m str -> opt Told                     Cells, Source where, or Ran q text
type Told = enum Cells | Source where arr byte | Ran q Outcome, text arr byte | ShareChanged

fn told m str -> opt Told = {
  let k = kind m
  let p = payload m
  if k == u32 MsgCellsChanged && p.len == 0 then return Some Cells
  if k == u32 MsgShareChanged && p.len == 0 then return Some ShareChanged
  if k == u32 MsgSourceChanged && p.len == 72 then {
    var n = 0
    while n < 72 && p[n] != 0 { n = n + 1 }
    return Some Source { copy p[0..n] }
  }
  if k == u32 MsgRunOutcome && p.len >= 24 && p.len <= 24 + RAN_TEXT_MAX then if let q = decode Outcome p[0..24] then return Some Ran { q, copy p[24..p.len] }
  None
}

-- Home's Run (cell/agent.h, AGENT_RUN; docs/home.md 7): a program of the
-- source graph, as lang names it, tests.clicker.main, built at where, a
-- ref or a session, on the Mac, which has the compiler, and started as the
-- compositor's client under <program>@<where>. The gateway passes it to
-- the Mac's agent service and answers at once; what became of it comes
-- later, unasked, as told's Ran with the id the MsgDone gave.
--   run g ref Gateway, program str, where str -> bool
--                                              MsgDone, the run's id, or SYS_E_INVALID,
--                                              -1, when the gateway has no agent port,
--                                              or RUN_OUT while the run asked before
--                                              has had no outcome: one at a time;
--                                              false for a field too long
type AskRun = rec
  kind MessageKind,
  size u32,
  id u32,
  reserved u32,
  program arr 128 byte,
  where arr 72 byte

-- SYS_E_FULL (cell/sys.h), as a MsgRun's MsgDone: a run is out already.
const RUN_OUT int = -5

fn run g ref Gateway, program str, where str -> bool = {
  if program.len >= 128 || where.len >= 72 then return false
  var a = AskRun { kind = MsgRun, size = 208 }
  for i in 0..program.len { a.program[i] = program[i] }
  for i in 0..where.len { a.where[i] = where[i] }
  send g.out (encode a)
}

-- struct agent_ran: what became of the run of id; status RunStarted with
-- the cell, RunFailed with the reason in the text, RunNoService when no
-- agent service on the Mac runs programs. Keep the status word so a new
-- runner status can still complete the matching run in Home.
type Outcome = rec
  id u32,
  status u32,
  cell u32,
  reserved u32,
  incarnation u64

type RunStatus = enum#u32 RunStarted#0 | RunFailed#1 | RunNoService#2

-- A Ran's text at most: one message, 4000 bytes, less a record's header and
-- the struct (cell/agent.h, AGENT_RAN_TEXT_MAX).
const RAN_TEXT_MAX int = 3968

-- A Say's author, to its NUL.
fn authorname q ThreadSay -> arr byte = {
  var n = 0
  while n < 32 && q.author[n] != 0 { n = n + 1 }
  copy q.author[0..n]
}

-- struct agent_thread with its header.
type TellThread = rec
  kind MessageKind,
  size u32,
  number u32,
  state ThreadState,
  messages u32,
  waiting u32,
  name arr 64 byte,
  summary arr 256 byte,
  branch arr 64 byte,
  session arr 64 byte,
  origin arr 64 byte

fn thread g ref Gateway, number u32, state ThreadState, messages u32, waiting u32, name str, summary str, branch str, session str, origin str -> bool = {
  if name.len >= 64 || summary.len >= 256 || branch.len >= 64 || session.len >= 64 || origin.len >= 64 then return false
  var t = TellThread { kind = MsgThread, size = 528, number = number, state = state, messages = messages, waiting = waiting }
  for i in 0..name.len { t.name[i] = name[i] }
  for i in 0..summary.len { t.summary[i] = summary[i] }
  for i in 0..branch.len { t.branch[i] = branch[i] }
  for i in 0..session.len { t.session[i] = session[i] }
  for i in 0..origin.len { t.origin[i] = origin[i] }
  send g.out (encode t)
}

-- struct agent_thread_message with its header and room for a text after
-- it: what one message holds.
type TellMessage = rec
  kind MessageKind,
  size u32,
  thread u32,
  sequence u32,
  who Author,
  reserved u32,
  author arr 32 byte,
  bytes arr THREAD_TEXT_MAX byte

fn threadmessage g ref Gateway, thread u32, sequence u32, who Author, author str, text str -> bool = {
  if author.len >= 32 || text.len == 0 || text.len > THREAD_TEXT_MAX then return false
  var a = TellMessage { kind = MsgThreadMessage, size = u32 (48 + text.len), thread = thread, sequence = sequence, who = who }
  for i in 0..author.len { a.author[i] = author[i] }
  for i in 0..text.len { a.bytes[i] = text[i] }
  let b = encode a
  send g.out (copy b[0..56 + text.len])
}

-- struct agent_done with its header.
type TellDone = rec
  kind MessageKind,
  size u32,
  request MessageKind,
  reserved u32,
  result int

fn finish g ref Gateway, request MessageKind, result int -> bool = send g.out (encode TellDone { kind = MsgDone, size = 16, request = request, result = result })

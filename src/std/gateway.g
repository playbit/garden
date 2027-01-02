-- Home's scene, gateway, clipboard, account, vault, llm, service, peer and
-- pairs channels.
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
  llm opt wchan llm.Open,
  service opt wchan service.Open,
  clipboard opt clipboard.Link,
  peer opt Peer,
  pairs opt Peer

-- The bytes to and from another Garden, on a boot that has the port
-- (docs/kvts.md, "Projects on one port").
type Peer = rec out wchan arr byte, inbox rchan arr byte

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
  service opt wchan service.Open,
  send opt wchan scene.Msg,
  recv opt rchan scene.Msg,
  gpusend opt wchan arr byte,
  gpurecv opt rchan arr byte,
  models opt wchan llm.Open

fn open boot rchan Boot -> opt Home = {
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

-- Init queues the optional clipboard, account, vault, llm, service, peer and
-- pairs grants before launching a packaged Home or sending Input to a source Home.
-- Both can then poll without waiting. The vault's is its control Channel,
-- whose packets are encoded std.vault records (SYS_BOOT_CLIENT_VAULT).
-- The llm cell's is the Channel to open conversations on (SYS_BOOT_CLIENT_LLM).
-- The access point's opens them with the hosting service (SYS_BOOT_CLIENT_SERVICE).
-- The peer port's bytes are a link's (SYS_BOOT_CLIENT_PEER, sys.home.link), and
-- the last is the compartment of the vault for its secrets (SYS_BOOT_CLIENT_PAIRS).
fn optionalgrants boot rchan Boot, home ref Home -> bool = {
  for _ in 0..7 {
    select {
      recv boot message => if let next = message then {
        var grant = next
        if grant.kind != u32 sys.BootClient then return false
        match grant.flags {
          0x80000000 => {
            if let tx = grant.gpusend then if let rx = grant.gpurecv then home.clipboard = Some clipboard.Link { out = tx, inbox = rx }
          }
          0x08000000 => {
            if let tx = grant.gpusend then if let rx = grant.gpurecv then home.peer = Some Peer { out = tx, inbox = rx }
          }
          0x04000000 => {
            if let tx = grant.gpusend then if let rx = grant.gpurecv then home.pairs = Some Peer { out = tx, inbox = rx }
          }
          0x40000000 => {
            if let tx = grant.send then if let rx = grant.recv then home.vault = Some Gateway { out = tx, inbox = rx }
          }
          0x10000000 => { if let tx = grant.models then home.llm = Some tx }
          0x20000000 => { if let tx = grant.service then home.service = Some tx }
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

type MessageKind = enum#u32 MsgPing#1 | MsgStop#4 | MsgCells#5 | MsgCaps#6 | MsgTree#7 | MsgSpaces#9 | MsgStart#11 | MsgBinaries#14 | MsgSource#22 | MsgThreads#23 | MsgThreadRead#24 | MsgThreadSay#25 | MsgThreadSet#26 | MsgPause#30 | MsgResume#31 | MsgLog#36 | MsgPropose#38 | MsgThreadFiles#40 | MsgThreadTests#41 | MsgLogData#127 | MsgPong#101 | MsgCell#102 | MsgCap#103 | MsgTreeHeader#104 | MsgNode#105 | MsgDone#107 | MsgError#108 | MsgSpace#109 | MsgBinary#110 | MsgPinned#111 | MsgSourceOut#115 | MsgSourceErr#116 | MsgThread#119 | MsgThreadMessage#120 | MsgCellsChanged#121 | MsgSourceChanged#122 | MsgShareChanged#125 | MsgStarted#126 | MsgThreadFile#130 | MsgThreadTest#131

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

-- Ask the local operator to review sys.garden.main at an immutable commit.
type Proposal = rec kind MessageKind, size u32, revision arr 32 byte

fn propose g ref Gateway, revision arr 32 byte -> bool = send g.out (encode Proposal { MsgPropose, 32, revision })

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

-- Home still needs window arrivals while the running list is closed.
fn cells g ref Gateway, all bool -> bool = {
  if all then return send g.out (encode Ask { kind = MsgCells })
  send g.out (encode AskCell { MsgCells, 4, u32 instance.ARM_CLIENTS })
}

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
  blit a.label[0..label.len] label
  send g.out (encode a)
}

-- Select and start a graphical client in one gateway turn. An empty
-- program selects the retained source hash in where. A draft includes
-- its session, branch and the digest of its base and working tree.
fn launch g ref Gateway, program str, where str, session str, revision arr 32 byte -> bool = {
  var a = AskSource { kind = MsgSource, op = SourceBuild, flags = SOURCE_LINK, base = revision }
  if !address (ref a) session where program "" then return false
  var q = AskStart { kind = MsgStart, size = 272 + 1376, flags = CLIENT }
  if session.len > 0 then a.flags = a.flags | SOURCE_IF_SESSION else if program.len == 0 then {
    if where.len != 64 then return false
    a.flags = a.flags | SOURCE_BUILD_PINNED
    blit q.label[0..7] "source-"
    blit q.label[7..71] where
  } else {
    let n = program.len
    if n + 1 + where.len >= 191 then return false
    blit q.label[0..n] program
    q.label[n] = 64
    blit q.label[n + 1..n + 1 + where.len] where
  }
  var packet = arr 1656 byte
  blit packet[0..280] (encode q)
  blit packet[280..1656] (encode a)[8..1384]
  send g.out (encode packet)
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
  blit q.link b[8..8 + q.link.len]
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

-- An edited namespace, a review and a selection may fill the Source
-- transfer (SOURCE_TEXT_MAX).
const NAMESPACE_MAX int = 1047200

-- The source graph's operations, a request's kind, and its flags
-- (cell/source.h), which say which fields each uses.
type SourceOp = enum#u32 SourceOpen#1 | SourceSessions#2 | SourceAbort#3 | SourcePut#4 | SourceReplaceAll#5 | SourceDelete#6 | SourceMove#7 | SourcePlace#8 | SourceImport#9 | SourceCommit#10 | SourceMerge#11 | SourceConflicts#12 | SourceShow#13 | SourceList#14 | SourceFind#15 | SourceCheck#16 | SourceHash#17 | SourceLog#18 | SourceDiff#19 | SourcePublish#22 | SourceAdd#23 | SourceStatus#24 | SourcePreview#28 | SourceInstalled#29 | SourceBuild#30 | SourceOnDemand#33 | SourceDerive#35 | SourceReview#36

const SOURCE_AFTER u32 = 1
const SOURCE_CHUNK u32 = 8
const SOURCE_BASE u32 = 2
const SOURCE_SESSION u32 = 4
const SOURCE_NAMESPACE u32 = 128
const SOURCE_DEFINITION u32 = 65536
const SOURCE_ONE_VERSION u32 = 131072
const SOURCE_FORMAT u32 = 262144
const SOURCE_TREE u32 = 16384
const SOURCE_REFS u32 = 8192
const SOURCE_HEAD u32 = 32768
const SOURCE_RESUME u32 = 4096
const SOURCE_IF_ROOT u32 = 16
const SOURCE_RUNTIME u32 = 1024
const SOURCE_BUILD_PINNED u32 = 512
const SOURCE_LINK u32 = 2048
const SOURCE_BINARY u32 = 524288
const SOURCE_IF_SESSION u32 = 64
const SOURCE_CONTINUE int = 4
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
  blit a.session[0..session.len] session
  blit a.where[0..where.len] where
  blit a.name[0..name.len] name
  blit a.other[0..other.len] other
  true
}

-- With SOURCE_IF_SESSION, base is the draft digest from cell/source.h and where its ref.
fn sourceat g ref Gateway, kind SourceOp, flags u32, session str, where str, name str, other str, text str, columns u32, base arr 32 byte -> bool = {
  var a = AskSource { kind = MsgSource, op = kind, flags = flags, text = u32 text.len, columns = columns, base = base }
  if text.len > (if kind == SourceReplaceAll then NAMESPACE_MAX else LONG_TEXT_MAX) || !address (ref a) session where name other then return false
  let first = if text.len < TEXT_MAX then text.len else TEXT_MAX
  blit a.bytes[0..first] text[0..first]
  a.size = u32 (1376 + text.len)
  let b = encode a
  send g.out (copy b[0..8 + 1376 + first]) && rest g text first
}

fn rest g ref Gateway, text str, start int -> bool = {
  var off = start
  while off < text.len {
    let n = if text.len - off < 4000 then text.len - off else 4000
    if !send g.out (copy text[off..off + n]) then return false
    off = off + n
  }
  true
}

-- A review's text and a selection's files can be longer than a transfer.
-- Then they go in pieces, each a message of its own with SOURCE_CHUNK, and
-- Source answers SOURCE_CONTINUE until the last. next says where the piece
-- after the one at offset starts, or total when that is the last.
const PIECE int = 40

fn next offset int, total int -> int = if offset == 0 && total <= NAMESPACE_MAX || total - offset < NAMESPACE_MAX - PIECE then total else offset + NAMESPACE_MAX - PIECE
fn put out ref buffer byte, bytes str = { for b in bytes { push out b } }

-- The source request with the piece of text at offset, without a header.
-- digest is the whole text's SHA-256.
fn piece kind SourceOp, flags u32, name str, text str, digest arr 32 byte, offset int -> buffer byte = {
  var out = buffer byte
  let whole = text.len <= NAMESPACE_MAX
  let end = next offset text.len
  let size = end - offset + (if whole then 0 else PIECE)
  var a = AskSource { kind = MsgSource, op = kind, flags = (if whole then flags else flags | SOURCE_CHUNK), text = u32 size, base = digest }
  if !address (ref a) "" "" name "" then return out
  put (ref out) (encode a)[8..1384]
  if !whole then {
    var head = arr PIECE byte
    store head 0 (u32 offset)
    store head 4 (u32 text.len)
    blit head[8..PIECE] digest
    put (ref out) head
  }
  put (ref out) text[offset..end]
  out
}

fn message kind MessageKind, first str, rest str -> buffer byte = {
  var out = buffer byte
  put (ref out) (encode Ask { kind, u32 (first.len + rest.len) })
  put (ref out) first
  put (ref out) rest
  out
}

-- The message that asks for a review of sys.review's text.
fn review text str, digest arr 32 byte, offset int -> buffer byte = message MsgSource "" (piece SourceReview 0 "" text digest offset)

-- The message that starts a program from exactly these files, as the bytes
-- that a review shows as its candidate. Nothing is installed or committed.
-- The program gets temporary storage and no access to the project, as a
-- draft's does. The last piece carries the START, which answers as launch
-- does.
fn preview program str, files str, digest arr 32 byte, offset int, test bool -> buffer byte = {
  let q = piece SourceDerive SOURCE_LINK program files digest offset
  if next offset files.len < files.len then return message MsgSource "" q
  message MsgStart (encode (previewed test))[8..280] q
}

-- The message that asks for that program's bytes, to run on another machine.
-- Nothing starts here. What Source says of the files' layout comes first.
fn binary program str, files str, digest arr 32 byte, offset int -> buffer byte = message MsgSource "" (piece SourceDerive SOURCE_BINARY program files digest offset)

-- What `lang fmt` writes for the G file at path among these files.
fn format path str, files str, digest arr 32 byte, offset int -> buffer byte = message MsgSource "" (piece SourceDerive SOURCE_FORMAT path files digest offset)

-- A test has no window. The gateway starts one at a time for Home, with
-- this much memory, and stops it after this long.
fn previewed test bool -> AskStart = if test then AskStart { kind = MsgStart, rammib = TEST_MIB } else AskStart { kind = MsgStart, flags = CLIENT }

const TEST_MIB u32 = 256
const TEST_SECONDS int = 60

-- Send a message that another cell may have made.
fn forward g ref Gateway, bytes str -> bool = rest g bytes 0

fn list g ref Gateway, where str, namespace str -> bool = source g SourceList 0 "" where namespace "" ""
fn show g ref Gateway, where str, name str -> bool = source g SourceShow 0 "" where name "" ""

-- show laid out for a page of columns, 20 to 400 (docs/lang.md 2, "Reading").
fn showat g ref Gateway, where str, name str, columns u32 -> bool = operation g SourceShow 0 "" where name "" "" columns

fn find g ref Gateway, where str, name str, refs bool -> bool = source g SourceFind (if refs then SOURCE_REFS else 0) "" where name "" ""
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

-- struct agent_thread_files: what an agent asks of the files of the branch
-- that a project's conversation belongs to. The path and a Save's bytes
-- follow it.
type ThreadFiles = rec
  thread u32,
  op u32,
  offset int,
  size int,
  revision fs.Token,
  digest arr 32 byte,
  path u32,
  reserved u32

type FilesOp = enum#u32 FilesList#1 | FilesRead#2 | FilesSave#3 | FilesRevision#4 | FilesBegin#5 | FilesPack#6 | FilesPublish#7 | FilesStandard#8

const THREAD_PATH_MAX int = 512
const THREAD_PIECE_MAX int = 3072
const THREAD_FILE_MAX int = 4194304
const FILES_ENTRIES int = 1024

-- Why a request for files was refused (cell/agent.h, AGENT_FILES_*).
const FILES_INVALID int = -1

const FILES_DENIED int = -301
const FILES_CLOSED int = -302
const FILES_MISSING int = -303
const FILES_CONFLICT int = -304
const FILES_EXISTS int = -305
const FILES_APART int = -306
const FILES_KIND int = -307
const FILES_LARGE int = -308
const FILES_FULL int = -309
const FILES_BUSY int = -310
const FILES_OFFLINE int = -311
const FILES_NAME int = -312
const FILES_WORKING int = -313
const FILES_UNREADABLE int = -314

-- struct agent_thread_tests: what an agent asks about tests of the branch
-- that a project's conversation belongs to. The program's name follows it,
-- then a message for the person who reviews.
type ThreadTests = rec
  thread u32,
  op u32,
  run u32,
  name u32,
  revision arr 32 byte

type TestsOp = enum#u32 TestsResults#1 | TestsRun#2 | TestsStop#3 | TestsReview#4

const TEST_NAME_MAX int = 128
const TEST_MESSAGE_MAX int = 1024
const TEST_MESSAGE_LINES int = 12
const TEST_OUTPUT_MAX int = 2048
const TEST_REVIEW u32 = 9
const TEST_PASSED u32 = 1
const TEST_CUT u32 = 2
const TEST_LATE u32 = 4
const TEST_CHECKED u32 = 8
const TEST_HOSTED u32 = 16
const TEST_PATHS_MAX int = 512
const TEST_TEXTS int = TEST_NAME_MAX + TEST_PATHS_MAX + TEST_OUTPUT_MAX

-- Why a request about tests was refused, beside the FILES_ reasons
-- (cell/agent.h, AGENT_TESTS_*).
const TESTS_DENIED int = -321

const TESTS_STALE int = -322
const TESTS_SPENT int = -323
const TESTS_BUSY int = -324
const TESTS_UNTESTED int = -325
const TESTS_MERGED int = -326

-- A thread request, decoded, with what follows its fields beside it.
type Asked = enum Threads | Read q ThreadRead | Say q ThreadSay, text arr byte | Set q ThreadSet, text arr byte | Files q ThreadFiles, text arr byte | Tests q ThreadTests, text arr byte

-- The thread request m is: None for a record that is none, or one the
-- gateway would not have sent, which it checked as these do.
fn asked m str -> opt Asked = {
  let k = kind m
  let p = payload m
  if k == u32 MsgThreads && p.len == 0 then return Some Threads
  if k == u32 MsgThreadRead then if let q = decode ThreadRead p then return Some Read { q }
  if k == u32 MsgThreadSay && p.len > 40 && p.len <= 40 + THREAD_TEXT_MAX then if let q = decode ThreadSay p[0..40] then return Some Say { q, copy p[40..p.len] }
  if k == u32 MsgThreadSet && p.len >= 8 && p.len <= 8 + THREAD_TEXT_MAX then if let q = decode ThreadSet p[0..8] then return Some Set { q, copy p[8..p.len] }
  if k == u32 MsgThreadFiles && p.len >= 88 && p.len <= 88 + THREAD_PATH_MAX + THREAD_PIECE_MAX then if let q = decode ThreadFiles p[0..88] then return Some Files { q, copy p[88..p.len] }
  if k == u32 MsgThreadTests && p.len >= 48 && p.len <= 48 + TEST_NAME_MAX + TEST_MESSAGE_MAX then if let q = decode ThreadTests p[0..48] then return Some Tests { q, copy p[48..p.len] }
  None
}

-- What the gateway tells the home unasked, between the answers to its
-- requests (cell/agent.h, AGENT_CELLS_CHANGED): the live list may be
-- stale, or a source operation of the
-- agent port's wrote the graph at where, a ref or a session, empty when it
-- wrote at more than one before the home took the news.
type Told = enum Cells | Source where arr byte | ShareChanged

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
  None
}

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
  blit t.name[0..name.len] name
  blit t.summary[0..summary.len] summary
  blit t.branch[0..branch.len] branch
  blit t.session[0..session.len] session
  blit t.origin[0..origin.len] origin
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
  blit a.author[0..author.len] author
  blit a.bytes[0..text.len] text
  let b = encode a
  send g.out (copy b[0..56 + text.len])
}

-- struct agent_thread_file with its header and room for a piece after it.
type TellFile = rec
  kind MessageKind,
  size u32,
  revision fs.Token,
  length int,
  folder u32,
  reserved u32,
  bytes arr THREAD_PIECE_MAX byte

fn threadfile g ref Gateway, revision fs.Token, length int, folder u32, text str -> bool = {
  if text.len > THREAD_PIECE_MAX then return false
  var a = TellFile { kind = MsgThreadFile, size = u32 (40 + text.len), revision = revision, length = length, folder = folder }
  blit a.bytes[0..text.len] text
  let b = encode a
  send g.out (copy b[0..48 + text.len])
}

-- struct agent_thread_test with its header and room for the program's name,
-- the paths and the text after it.
type TellTest = rec
  kind MessageKind,
  size u32,
  run u32,
  state u32,
  code int,
  revision arr 32 byte,
  input arr 32 byte,
  base arr 32 byte,
  flags u32,
  name u32,
  unformatted u32,
  paths u32,
  bytes arr TEST_TEXTS byte

-- first has every field but the sizes and the bytes.
fn threadtest g ref Gateway, first TellTest, name str, paths str, text str -> bool = {
  if name.len > TEST_NAME_MAX || paths.len > TEST_PATHS_MAX || text.len > TEST_OUTPUT_MAX then return false
  var a = first
  let start = name.len + paths.len
  let end = start + text.len
  a.kind = MsgThreadTest
  a.size = u32 (128 + end)
  a.name = u32 name.len
  a.paths = u32 paths.len
  blit a.bytes[0..name.len] name
  blit a.bytes[name.len..start] paths
  blit a.bytes[start..end] text
  let b = encode a
  send g.out (copy b[0..136 + end])
}

-- struct agent_done with its header.
type TellDone = rec
  kind MessageKind,
  size u32,
  request MessageKind,
  reserved u32,
  result int

fn finish g ref Gateway, request MessageKind, result int -> bool = send g.out (encode TellDone { kind = MsgDone, size = 16, request = request, result = result })

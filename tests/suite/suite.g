-- A Garden that builds a batch of G tests from source and runs them. root is
-- its first cell and speaks the agent port's own records (cell/agent.h): a
-- PUSH brings a job, a watched START of its hash launches supervise as one
-- cell, that cell's COMPLETED is the batch's status, and LOG its result. The
-- compiler is tools/compiler/batch.g's. tests/suite.py is the other end.
--
-- A job is a 120-byte header, then the support objects, the source and the
-- tests to run. Support and source that the worker holds already are left
-- out. An edit is the frames of the changed files.
const SUPPORT int = 0 -- bytes of support objects, 0 for those held
const BASE int = 4 -- bytes of the path before the source
const SOURCE int = 8 -- bytes of source_file frames
const WHOLE int = 12 -- 1 for a whole tree, 0 for changed files
const TESTS int = 16
const WORKERS int = 20
const COMPILE_SECONDS int = 24
const TEST_MS int = 28
const BUDGET_MIB int = 32
const TREE_HASH int = 40 -- of the path and the source, once changed
const SUPPORT_HASH int = 72
const NONCE int = 104 -- 16 bytes, so that no two jobs have one hash
const HEADER int = 120

-- A test is the code and boot hashes lang found, then its name.
const WANT int = 64

const MIB int = 1048576
const DETAILS_MAX int = 4000
const OUTPUT_MAX int = 1000
const TESTS_MAX int = 64
const TREE_MAX int = 16 * 1024 * 1024
const STORE_MAX int = 48 * 1024 * 1024
const JOB_MAX int = 48 * 1024 * 1024

-- What outlives a batch, beside the tree. The store has this head, an index
-- of binaries under SHA-256 keys, then the support objects and the binaries.
const HELD_SUPPORT int = 0
const HELD_TREE int = 32
const SUPPORT_SIZE int = 64
const TREE_SIZE int = 72
const COUNT int = 80
const USED int = 88
const INDEX int = 4096
const ENTRY int = 48
const ENTRIES_MAX int = 2048
const DATA int = 106496

-- The tree and the store pass from batch to batch. A supervisor that dies
-- does not give them back, and the next one starts with empty ones.
type Kept = rec tree opt cap Memory, store opt cap Memory

type Job = rec
  runner wchan Ask,
  input cap Memory,
  size int,
  back wchan Kept,
  kept Kept,
  compiler arr 32 byte

-- An unfinished test is Lost, one that never started NotRun. Either makes
-- the batch incomplete.
const NOT_RUN int = 0
const PASSED int = 1
const FAILED int = 2
const LOST int = 3

-- Only the first cell can start a program of its own. It runs a test for the
-- supervisor and says how that exact cell ended, with its log. An index below
-- zero refused the start.
type Ask = rec image cap Memory, size int, place int, budget int, ms int, reply wchan Ran
type Ran = rec index int, incarnation u64, code int, expired bool, us int, logged int, log opt cap Memory, others int -- others is how many cells the test started


type Test = rec
  state int,
  offset int,
  size int,
  built bool,
  code int,
  index int,
  incarnation u64,
  us int,
  others int

type Run = rec
  tests arr 64 Test,
  names arr 64 batch.Name,
  count int,
  compiled int

fn equal a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

fn say out ref buffer byte, text str = {
  for b in text { push out b }
}

fn number out ref buffer byte, n int = {
  var digits = arr 20 byte
  var i = 20
  var left = if n < 0 then -n else n
  loop {
    i = i - 1
    digits[i] = byte (48 + left % 10)
    left = left / 10
    if left == 0 then break
  }
  if n < 0 then push out 45
  say out digits[i..20]
}

fn hex out ref buffer byte, bytes str = {
  for b in bytes {
    push out "0123456789abcdef"[int b / 16]
    push out "0123456789abcdef"[int b % 16]
  }
}

fn frame source str, pos int -> int = (8 + int (load u32 source pos) + int (load u32 source (pos + 4)) + 7) / 8 * 8

-- Where the file is in the source, or -1.
fn find source str, path str -> int = {
  var pos = 0
  while pos < source.len {
    let n = int (load u32 source pos)
    if equal source[pos + 8..pos + 8 + n] path then return pos
    pos = pos + frame source pos
  }
  -1
}

-- Put changed files in the place of the ones held. Returns the new size, or
-- -1 for a file that is not there.
fn replace tree view byte, base int, size int, changes str -> int = {
  var end = size
  var pos = 0
  while pos < changes.len {
    let n = frame changes pos
    let name = int (load u32 changes pos)
    let place = find tree[base..end] changes[pos + 8..pos + 8 + name]
    if place < 0 then return -1
    let start = base + place
    let old = frame tree[base..end] place
    if end - old + n > tree.len then return -1
    std.blit tree[start + n..end - old + n] tree[start + old..end]
    std.blit tree[start..start + n] changes[pos..pos + n]
    end = end - old + n
    pos = pos + n
  }
  end
}

-- A name's file is its namespace. Its `-- run: ` lines are what its cell
-- should print, in order and nothing else. Bedrock's are about other cells.
fn expected source str, name str -> arr byte = {
  var path = buffer byte
  var last = 0
  for i in 0..name.len { if name[i] == 46 then last = i }
  for i in 0..last { push path (if name[i] == 46 then byte 47 else name[i]) }
  say path ".g"
  var out = buffer byte
  let place = find source path[0..path.len]
  if place < 0 then return copy ""
  let start = place + 8 + int (load u32 source place)
  let text = source[start..start + int (load u32 source (place + 4))]
  var pos = 0
  while pos < text.len {
    var end = pos
    while end < text.len && text[end] != 10 { end = end + 1 }
    let line = text[pos..end]
    if line.len >= 8 && equal line[0..8] "-- run: " then {
      let said = line[8..line.len]
      if said.len < 9 || !equal said[0..9] "bedrock: " then {
        if out.len > 0 then push out 10
        say out said
      }
    }
    pos = end + 1
  }
  copy out[0..out.len]
}

fn digit b byte -> bool = b >= 48 && b <= 57

-- <us>, <ms>, <ns>, <ticks> and <n> stand for digits. <n.n> and <n.nn> have
-- one and two after a point, as in tests/compiler/suite.py.
fn slot text str -> int, int = {
  let words = "<us>   <ms>   <ns>   <ticks><n>    <n.n>  <n.nn> "
  let sizes = "4447356"
  for i in 0..7 {
    let n = int sizes[i] - 48
    if text.len >= n && equal text[0..n] words[i * 7..i * 7 + n] then return n, (if i < 5 then 0 else i - 4)
  }
  0, 0
}

fn matches want str, got str -> bool = {
  var i = 0
  var j = 0
  while i < want.len {
    let n, decimals = if want[i] == 60 then slot want[i..want.len] else 0, 0
    if n == 0 then {
      if j >= got.len || want[i] != got[j] then return false
      i = i + 1
      j = j + 1
      continue
    }
    let start = j
    while j < got.len && digit got[j] { j = j + 1 }
    if j == start then return false
    if decimals > 0 then {
      if j + decimals >= got.len || got[j] != 46 then return false
      for k in 1..decimals + 1 { if !digit got[j + k] then return false }
      j = j + 1 + decimals
    }
    i = i + n
  }
  j == got.len
}

fn held disk str, place int -> int = int (load u64 disk place)

-- Where the binary under key is and its size, or zeros.
fn lookup disk str, key arr 32 byte -> int, int = {
  for i in 0..held disk COUNT {
    let place = INDEX + i * ENTRY
    if equal disk[place..place + 32] key then return held disk (place + 32), held disk (place + 40)
  }
  0, 0
}

fn enter disk view byte, key arr 32 byte, offset int, size int = {
  let count = held disk COUNT
  if count == ENTRIES_MAX then return
  let place = INDEX + count * ENTRY
  std.blit disk[place..place + 32] key
  store disk (place + 32) (u64 offset)
  store disk (place + 40) (u64 size)
  store disk COUNT (u64 (count + 1))
}

-- Returns where the image is, or 0 without room.
fn keep disk view byte, image str -> int = {
  let place = held disk USED
  if place + image.len > disk.len then return 0
  std.blit disk[place..place + image.len] image
  store disk USED (u64 ((place + image.len + 15) / 16 * 16))
  place
}

fn keyed first str, second str -> arr 32 byte = {
  var both = buffer byte
  say both first
  say both second
  sha256 both[0..both.len]
}

fn asker wanted rchan batch.Name, ask wchan batch.Name = {
  for name in wanted { try send ask name }
}

-- The compiler's own trouble is no program's fault (batch.run).
fn trouble why str -> bool = why.len >= 18 && equal why[0..18] "the compiler cell "

fn report out ref buffer byte, name str, state str, why str = {
  say out "suite: "
  say out name
  say out " "
  say out state
  say out ": "
  say out why
  if why.len == 0 || why[why.len - 1] != 10 then push out 10
}

-- A binary is run only if it is the program that lang checked here before.
fn admit run ref Run, i int, disk str, wants str, notes ref buffer byte = {
  let test = run.tests[i]
  let image = disk[test.offset..test.offset + test.size]
  let trailer = image[image.len - 140..image.len]
  if !equal trailer[0..8] "GRNPRG4\0" || !equal trailer[8..72] wants[i * WANT..(i + 1) * WANT] then {
    report notes run.names[i].bytes[0..run.names[i].size] "not run" "the two checkers disagree"
    run.tests[i].size = 0
  }
}

-- Keep what a compiler made, or say why there is nothing.
fn settle run ref Run, answer batch.Answer, key arr 32 byte, disk view byte, notes ref buffer byte = {
  let i = int answer.id
  let bytes = map slice byte answer.output
  let name = run.names[i]
  if answer.kind == batch.BINARY then {
    let offset = keep disk bytes[0..answer.size]
    if offset == 0 then {
      report notes name.bytes[0..name.size] "not run" "no room to keep its binary"
      return
    }
    run.tests[i].offset = offset
    run.tests[i].size = answer.size
    run.tests[i].built = true
    run.compiled = run.compiled + 1
    enter disk key offset answer.size
  } else if trouble bytes[0..answer.size] then {
    report notes name.bytes[0..name.size] "not run" bytes[0..answer.size]
  } else {
    run.tests[i].state = FAILED
    report notes name.bytes[0..name.size] "refused" bytes[0..answer.size]
  }
}

-- Compile what is not kept. One cell reads the source, and each program
-- compiles in a cell of its own, workers at once.
fn build run ref Run, header str, source cap Memory, disk view byte, base int, notes ref buffer byte = {
  let workers = int (load u32 header WORKERS)
  let seconds = int (load u32 header COMPILE_SECONDS)
  let digest = copy disk[HELD_SUPPORT..HELD_SUPPORT + 32]
  let named, wanted = channel batch.Name 64
  var missing = 0
  for i in 0..run.count {
    let name = run.names[i]
    let offset, size = lookup disk (keyed disk[HELD_SUPPORT..HELD_TREE + 32] name.bytes[0..name.size])
    run.tests[i].offset = offset
    run.tests[i].size = size
    if size == 0 then {
      try send named name
      missing = missing + 1
    }
  }
  drop named
  if missing == 0 then return
  let supported = held disk SUPPORT_SIZE
  let support = try memcreate (batch.pages supported)
  {
    let bytes = try map support
    std.blit bytes[0..supported] disk[DATA..DATA + supported]
  }
  let send_tree, trees = channel batch.Tree 1
  let ask, names = channel batch.Name 16
  let reply, prepared = channel batch.Prepared 1
  let preparer = try spawn cell batch.prepare trees names reply
  try send send_tree batch.Tree { clone source, base, held disk TREE_SIZE }
  let asking = spawn coro asker wanted ask
  let jobs, queue = channel batch.Request
  let answers, results = channel batch.Answer 64
  var running = arr 16 opt task int
  for i in 0..workers { running[i] = Some (spawn coro batch.worker (clone queue) (clone answers) seconds) }
  drop queue
  var keys = arr 64 arr 32 byte
  for item in prepared {
    -- An output is a Memory of the largest program's size, so let none wait.
    loop {
      select {
        recv results message => {
          let answer = try message
          let id = int answer.id
          settle run answer keys[id] disk notes
        }
        default => break
      }
    }
    let i = int item.id
    if item.refused then {
      try send answers batch.Answer { item.id, batch.DIAGNOSTIC, item.size, clone item.output }
      continue
    }
    let records = map slice byte item.output
    keys[i] = keyed digest records[0..item.size]
    let offset, size = lookup disk keys[i]
    if size > 0 then {
      run.tests[i].offset = offset
      run.tests[i].size = size
    } else try send jobs batch.Request { item.id, clone item.output, item.size, clone support }
  }
  drop jobs
  drop answers
  let _ = await asking
  for answer in results { 
    let id = int answer.id
    settle run answer keys[id] disk notes
  }
  let status = await preparer
  if let code = status then { if code != 0 then say notes "suite: the source reader failed\n" }
  for i in 0..run.count {
    let test = run.tests[i]
    let name = run.names[i]
    if test.size > 0 then enter disk (keyed disk[HELD_SUPPORT..HELD_TREE + 32] name.bytes[0..name.size]) test.offset test.size
  }
}

-- The text a cell printed is the log's, if none of its 32 chunks was lost.
-- Bedrock's own words about the cell are kept apart from it.
fn judge test ref Test, ran ref Ran, want str, name str, notes ref buffer byte = {
  let n = ran.logged
  let memory = ran.log
  let page = map slice byte (try memory)
  var printed = buffer byte
  var all = buffer byte
  let chunks = if n < 16 then 0 else (n - 16) / 272
  for i in 0..chunks {
    let chunk = page[16 + i * 272..288 + i * 272]
    let size = int (load u32 chunk 8)
    if load u32 chunk 268 == 0 then say printed chunk[12..12 + size]
    say all chunk[12..12 + size]
  }
  var why = buffer byte
  if n < 16 || load u64 page 0 != u64 chunks || load int page 8 != test.code then {
    test.state = LOST
    say why "its output is not all there"
  } else if ran.expired then {
    test.state = FAILED
    say why "it was still running at its deadline"
  } else if test.code != 0 then {
    test.state = FAILED
    if test.code == std.cell.FAULTED then say why "faulted" else {
      say why "exited with "
      number why test.code
    }
  } else {
    let end = if printed.len > 0 && printed[printed.len - 1] == 10 then printed.len - 1 else printed.len
    if want.len == 0 || matches want printed[0..end] then {
      test.state = PASSED
      return
    }
    test.state = FAILED
    say why "exited with 0, but its output is not what its file says"
  }
  report notes name (if test.state == LOST then "unknown" else "failed") why[0..why.len]
  say notes all[(if all.len > OUTPUT_MAX then all.len - OUTPUT_MAX else 0)..all.len]
}

-- Have one test run, once.
fn execute runner wchan Ask, test ref Test, place int, disk str, ms int, budget int, want str, name str, notes ref buffer byte = {
  let image = try memcreate (batch.pages test.size)
  {
    let bytes = try map image
    std.blit bytes[0..test.size] disk[test.offset..test.offset + test.size]
  }
  let reply, answers = channel Ran 1
  test.state = LOST
  try send runner Ask { image, test.size, place, budget, ms, reply }
  var ran = try recv answers
  if ran.index < 0 then {
    var why = buffer byte
    say why "its start was refused with "
    number why ran.index
    test.state = NOT_RUN
    report notes name "not run" why[0..why.len]
    return
  }
  test.index = ran.index
  test.incarnation = ran.incarnation
  test.code = ran.code
  test.us = ran.us
  test.others = ran.others
  judge test ran want name notes
}

-- Take the job's support and source. Returns false if this worker does not
-- hold what an edit is of. The client then sends all of it.
fn receive input str, disk view byte, tree view byte -> bool = {
  let supported = int (load u32 input SUPPORT)
  let base = int (load u32 input BASE)
  let source = int (load u32 input SOURCE)
  var pos = HEADER
  if supported > 0 then {
    let support = input[pos..pos + supported]
    if !equal (sha256 support) input[SUPPORT_HASH..SUPPORT_HASH + 32] then return false
    store disk COUNT (u64 0)
    std.blit disk[DATA..DATA + supported] support
    std.blit disk[HELD_SUPPORT..HELD_SUPPORT + 32] input[SUPPORT_HASH..SUPPORT_HASH + 32]
    store disk SUPPORT_SIZE (u64 supported)
    store disk USED (u64 ((DATA + supported + 15) / 16 * 16))
    pos = pos + supported
  } else if !equal disk[HELD_SUPPORT..HELD_SUPPORT + 32] input[SUPPORT_HASH..SUPPORT_HASH + 32] then return false
  if held disk USED > disk.len / 2 then {
    store disk COUNT (u64 0)
    store disk USED (u64 ((DATA + held disk SUPPORT_SIZE + 15) / 16 * 16))
  }
  let hash = input[TREE_HASH..TREE_HASH + 32]
  if source == 0 then return equal disk[HELD_TREE..HELD_TREE + 32] hash
  let size = held disk TREE_SIZE
  let none = arr 32 byte
  std.blit disk[HELD_TREE..HELD_TREE + 32] none
  let bytes = input[pos..pos + base + source]
  let end = if load u32 input WHOLE == 1 then {
    std.blit tree[0..bytes.len] bytes
    bytes.len
  } else replace tree base size bytes[base..bytes.len]
  if end < 0 || !equal (sha256 tree[0..end]) hash then return false
  store disk TREE_SIZE (u64 end)
  std.blit disk[HELD_TREE..HELD_TREE + 32] hash
  true
}

-- The log keeps a cell's last 32 lines of up to 256 bytes. Fold the text into
-- whole ones, with a vertical tab for each newline.
fn fold text str = {
  var line = arr 256 byte
  var n = 0
  for b in text {
    line[n] = if b == 10 then byte 11 else b
    n = n + 1
    if n == 255 then {
      line[n] = 10
      print line
      n = 0
    }
  }
  if n > 0 then print line[0..n] "\n"
}

-- Details of what did not pass, cut to 16 lines, then the tests, which take 14
-- when there are 64. So the tests are always there.
fn summary run ref Run, compiler str, nonce str, disk str, notes str, status int, times str = {
  var out = buffer byte
  say out "suite: source "
  hex out disk[HELD_TREE..HELD_TREE + 32]
  say out " support "
  hex out disk[HELD_SUPPORT..HELD_SUPPORT + 8]
  say out " compiler "
  hex out compiler[0..8]
  say out " job "
  hex out nonce
  say out "\nsuite: tests\n"
  for i in 0..run.count {
    let test = run.tests[i]
    number out i
    push out 32
    push out "npfu"[test.state]
    push out 32
    number out test.code
    push out 32
    number out test.index
    push out 58
    number out (int test.incarnation)
    push out 32
    number out test.us
    say out (if test.built then " built " else " kept ")
    let digest = if test.size > 0 then sha256 disk[test.offset..test.offset + test.size] else arr 32 byte
    hex out digest[0..8]
    push out 32
    number out test.others
    push out 10
  }
  say out times
  say out "suite: end "
  number out status
  push out 10
  var details = buffer byte
  if notes.len > DETAILS_MAX then {
    say details notes[0..DETAILS_MAX]
    say details "\nsuite: and "
    number details (notes.len - DETAILS_MAX)
    say details " bytes more\n"
  } else say details notes
  fold details[0..details.len]
  fold out[0..out.len]
}

-- One batch. Exits with 0 if every test passed, 1 if one failed, and 2 if
-- one did not run or how it ended is not known.
fn supervise given Job = {
  var job = given
  let began = monotime ()
  let input = map slice byte job.input
  let held_tree = job.kept.tree
  let held_store = job.kept.store
  var source = try held_tree
  var store = try held_store
  var status = 0
  {
    let tree = try map source
    let disk = try map store
    status = work job input (clone source) tree disk began
  }
  try send job.back Kept { Some source, Some store }
  exit status
}

fn work job ref Job, input str, source cap Memory, tree view byte, disk view byte, began MonoTime -> int = {
  if !receive input disk tree then {
    var out = buffer byte
    say out "suite: base "
    hex out input[NONCE..HEADER]
    push out 10
    print out[0..out.len]
    return 2
  }
  let base = int (load u32 input BASE)
  var run = Run { count = int (load u32 input TESTS) }
  let limit = int (load u32 input TEST_MS)
  let budget = int (load u32 input BUDGET_MIB) * MIB
  assert run.count > 0 && run.count <= TESTS_MAX
  var pos = HEADER + int (load u32 input SUPPORT)
  if load u32 input SOURCE > 0 then pos = pos + base + int (load u32 input SOURCE)
  var wants = buffer byte
  for i in 0..run.count {
    say wants input[pos..pos + WANT]
    let n = int (load u32 input (pos + WANT))
    assert n <= 584
    run.names[i].id = u32 i
    run.names[i].size = n
    std.blit run.names[i].bytes[0..n] input[pos + WANT + 4..pos + WANT + 4 + n]
    pos = pos + WANT + 4 + n
  }
  var notes = buffer byte
  let received = monotime ()
  build run input source disk base notes
  let compiled = monotime ()
  for i in 0..run.count {
    if run.tests[i].size > 0 then admit run i disk wants[0..wants.len] notes
    if run.tests[i].size == 0 then continue
    let name = run.names[i]
    let want = expected tree[base..held disk TREE_SIZE] name.bytes[0..name.size]
    execute (clone job.runner) run.tests[i] i disk limit budget want name.bytes[0..name.size] notes
  }
  var status = 0
  for i in 0..run.count {
    let state = run.tests[i].state
    if state == NOT_RUN || state == LOST then status = 2 else if state == FAILED && status == 0 then status = 1
  }
  let ended = monotime ()
  var times = buffer byte
  say times "suite: us receive "
  number times (int ((received - began) / 1us))
  say times " build "
  number times (int ((compiled - received) / 1us))
  say times " run "
  number times (int ((ended - compiled) / 1us))
  say times " compiled "
  number times run.compiled
  push times 10
  summary run job.compiler input[NONCE..HEADER] disk notes[0..notes.len] status times[0..times.len]
  status
}

-- The agent port's records (cell/agent.h).
const PING u32 = 1
const STOP u32 = 4
const CELLS u32 = 5
const HALT u32 = 8
const PUSH u32 = 10
const START u32 = 11
const LOG u32 = 36
const FORGET u32 = 39
const PONG u32 = 101
const CELL u32 = 102
const DONE u32 = 107
const ERROR u32 = 108
const BINARY u32 = 110
const STARTED u32 = 126
const LOG_DATA u32 = 127
const COMPLETED u32 = 129
const WATCH u32 = 64
const RECORD_MAX int = 1048576
const INVALID int = -1
const BUSY int = -7
const NO_BINARY int = -32

global packet arr 1048584 byte

type Target = rec cell u32, reserved u32, incarnation u64

type State = rec
  authority cap Instance,
  image cap Memory,
  size int,
  compiler arr 32 byte,
  tree opt cap Memory,
  store opt cap Memory,
  back wchan Kept,
  given rchan Kept,
  out wchan arr byte,
  ended wchan int,
  asks wchan Ask,
  over wchan int,
  batching opt task int,
  testing opt task int,
  test opt wchan Ran,
  tested Ran,
  began MonoTime,
  deadline opt MonoTime,
  code opt int,
  upload opt cap Memory,
  total int,
  have int,
  ready bool,
  hash arr 32 byte,
  live bool,
  watched bool,
  target Target,
  fresh bool,
  starts arr 128 u64 -- a slot's incarnation when last looked at

fn emit out wchan arr byte, kind u32, payload str = {
  var chunk = arr 4000 byte
  store chunk 0 kind
  store chunk 4 (u32 payload.len)
  var pos = if payload.len < 3992 then payload.len else 3992
  std.blit chunk[8..8 + pos] payload[0..pos]
  try send out (copy chunk[0..8 + pos])
  while pos < payload.len {
    let end = if payload.len - pos > 4000 then pos + 4000 else payload.len
    try send out (copy payload[pos..end])
    pos = end
  }
}

type Done = rec kind u32, reserved u32, result int

fn done s ref State, kind u32, result int = emit (clone s.out) DONE (encode Done { kind, 0, result })

-- Dropping its task would drop the cell, and so end it.
fn watch owner cell, ended wchan int -> int = {
  let status = await owner
  let code = if let n = status then n else std.cell.STOPPED
  try send ended code
  code
}

-- A piece of a job. The one after its last names it by its hash.
fn upload s ref State, payload str = {
  let total = int (load u64 payload 0)
  let offset = int (load u64 payload 8)
  let n = payload.len - 16
  if offset == 0 then {
    s.upload = None
    s.ready = false
    if total <= 0 || total > JOB_MAX then {
      done s PUSH INVALID
      return
    }
    s.upload = memcreate (batch.pages total)
    s.total = total
    s.have = 0
  }
  var result = INVALID
  if let memory = s.upload then {
    if total == s.total && offset == s.have && offset + n <= total then {
      let bytes = try map memory
      std.blit bytes[offset..offset + n] payload[16..payload.len]
      s.have = offset + n
      result = if s.have == total then 0 else 2
      if result == 0 then {
        s.hash = sha256 bytes[0..total]
        s.ready = true
      }
    }
    s.upload = Some memory
  }
  if result == 0 then {
    var row = arr 40 byte
    std.blit row[0..32] s.hash
    store row 32 (u64 total)
    emit (clone s.out) BINARY row
  }
  done s PUSH result
}

-- A job runs at most once: its START takes it.
fn start s ref State, payload str = {
  if s.live then {
    done s START BUSY
    return
  }
  if !s.ready || !equal payload[0..32] s.hash then {
    done s START NO_BINARY
    return
  }
  var length = 0
  while length < 231 && payload[40 + length] != 0 { length = length + 1 }
  let label = payload[40..40 + length]
  let budget = int (load u32 payload 36) * MIB
  let taken = s.upload
  s.upload = None
  s.ready = false
  let opened, heap, data = std.instance.spaces s.authority label
  if opened != 0 then {
    done s START opened
    return
  }
  let tree = if let memory = s.tree then memory else try memcreate TREE_MAX
  let store = if let memory = s.store then memory else try memcreate STORE_MAX
  var grants = Launch { None, heap, data, Some Job { clone s.asks, try taken, s.total, clone s.back, Kept { Some tree, Some store }, s.compiler } }
  let index, incarnation, child = std.instance.start s.authority label s.image s.size grants.assets budget grants.heap grants.data grants.job
  if index < 0 then {
    done s START index
    return
  }
  s.live = true
  s.fresh = true
  s.watched = load u32 payload 32 & WATCH != 0
  s.target = Target { u32 index, 0, incarnation }
  -- A client that lost its link before STARTED looks for its batch here, as
  -- an ended cell has no name. Not to be found says nothing: the log is short.
  print "suite: batch " label " " index " " incarnation "\n"
  s.batching = Some (spawn coro watch (try child) (clone s.ended))
  emit (clone s.out) STARTED (encode s.target)
  done s START index
}

type Launch = rec assets opt cap Memory, heap opt cap Space, data opt cap Space, job opt Job

fn cells s ref State = {
  var page = arr 4096 byte
  var next = u64 0
  var total = 0
  loop {
    let n = std.instance.inspect s.authority std.instance.CELLS next 0 page
    if n <= 0 then break
    for i in 0..n { emit (clone s.out) CELL page[i * 256..i * 256 + 256] }
    total = total + n
    next = u64 (load u32 page ((n - 1) * 256)) + 1
  }
  done s CELLS total
}

fn record s ref State, kind u32, payload str = {
  if kind == PING && payload.len == 8 then emit (clone s.out) PONG payload
  else if kind == PUSH && payload.len > 16 then upload s payload
  else if kind == START && payload.len == 272 then start s payload
  else if kind == CELLS && payload.len == 0 then cells s
  else if (kind == LOG || kind == STOP || kind == FORGET) && payload.len == 16 then {
    let target = try decode Target payload
    var result = INVALID
    if kind == STOP then result = std.instance.stop s.authority (int target.cell) target.incarnation
    if kind == FORGET then {
      if s.live && target.incarnation == s.target.incarnation then s.watched = false
      result = 0
    }
    if kind == LOG then {
      var page = arr 8720 byte
      result = std.instance.inspect s.authority std.instance.LOG (u64 target.cell) target.incarnation page
      if result >= 0 then emit (clone s.out) LOG_DATA page[0..result]
    }
    done s kind result
  } else if kind == HALT && payload.len == 0 then {
    done s kind 0
    exit 0
  } else {
    var row = arr 16 byte
    store row 0 kind
    store row 4 (u32 payload.len)
    store row 8 (u32 1)
    emit (clone s.out) ERROR row
  }
}

fn completed s ref State = {
  let ended = s.code
  let code = try ended
  s.code = None
  s.live = false
  select {
    recv s.given message => {
      var kept = try message
      s.tree = kept.tree
      s.store = kept.store
    }
    default => {}
  }
  if !s.watched then return
  var row = arr 32 byte
  std.blit row[0..16] (encode s.target)
  store row 16 code
  store row 24 (u64 1)
  emit (clone s.out) COMPLETED row
}

type Grants = rec assets opt cap Memory, heap opt cap Space, data opt cap Space

-- A test's label is its place in the batch, so all batches use the same few
-- heaps and stores. That is right only for programs that commit nothing. The
-- client refuses the others, by the writer flag lang gives.
fn begin s ref State, given Ask = {
  var ask = given
  var label = buffer byte
  say label "test/"
  number label ask.place
  let opened, heap, data = std.instance.spaces s.authority label[0..label.len]
  var grants = Grants { None, heap, data }
  -- What started before a batch's first test compiled for it.
  if s.fresh then { let _ = others s }
  s.fresh = false
  s.began = monotime ()
  let index, incarnation, child = std.instance.start0 s.authority label[0..label.len] ask.image ask.size grants.assets ask.budget grants.heap grants.data
  if index < 0 then {
    try send ask.reply Ran { index = if opened < 0 then opened else index }
    return
  }
  s.tested = Ran { index = index, incarnation = incarnation }
  s.deadline = Some (s.began + ask.ms * 1ms)
  s.test = Some (clone ask.reply)
  s.testing = Some (spawn coro watch (try child) (clone s.over))
}

fn end s ref State, expired bool = {
  s.tested.expired = expired
  s.deadline = None
  let _ = std.instance.stop s.authority s.tested.index s.tested.incarnation
}

-- How many cells started since the last look. A test is judged by its own cell
-- alone. A slot keeps the words and the end of its last cell only, so what the
-- others did cannot be told for sure, and the result says how many there were.
-- Bedrock gives the lowest free slot, so the first one never used is the end.
-- One that took more than 256 starts since the last look passes for that.
fn others s ref State -> int = {
  var page = arr 8720 byte
  var count = 0
  for i in 1..s.starts.len {
    let was = s.starts[i]
    if was != 0 && std.instance.inspect s.authority std.instance.LOG (u64 i) was page >= 0 then continue
    var now = was + 1
    while now <= was + 256 && std.instance.inspect s.authority std.instance.LOG (u64 i) now page < 0 { now = now + 1 }
    if now > was + 256 then return count
    s.starts[i] = now
    count = count + int (now - was)
  }
  return count
}

fn tell s ref State, code int = {
  var ran = Ran { index = s.tested.index, incarnation = s.tested.incarnation, expired = s.tested.expired }
  ran.code = code
  ran.us = int ((monotime () - s.began) / 1us)
  var page = arr 8720 byte
  ran.logged = std.instance.inspect s.authority std.instance.LOG (u64 ran.index) ran.incarnation page
  let memory = try memcreate 12288
  assert memwrite memory 0 page
  ran.log = Some memory
  s.starts[ran.index] = ran.incarnation
  ran.others = others s
  s.deadline = None
  let reply = s.test
  s.test = None
  -- A supervisor that was stopped is not there to hear it.
  if let tx = reply then { let _ = send tx ran }
  if let _ = s.code then completed s
}

-- A batch is over when its supervisor and its test are.
fn supervised s ref State, code int = {
  s.code = Some code
  if let reply = s.test then {
    s.test = Some reply
    end s false
  } else completed s
}

type Rights = rec authority opt cap Instance, port opt cap Mailbox

fn root boots rchan std.instance.Boot = {
  var grants = Rights { }
  var image = std.instance.Boot { }
  loop {
    var boot = try recv boots
    if boot.kind == 7 then grants.authority = boot.instance
    if boot.kind == 6 then grants.port = boot.port
    if boot.kind == 12 then {
      image = boot
      break
    }
  }
  drop boots
  let port = grants.port
  let authority = grants.authority
  let memory = image.memory
  let out, input = std.mailbox.split arr byte (try port)
  let program = try memory
  let digest = sha256 (map slice byte program)[0..image.code]
  let ended, ends = channel int 1
  let over, overs = channel int 1
  let asks, asked = channel Ask 1
  let back, given = channel Kept 1
  var s = State { compiler = digest, authority = try authority, image = program, size = image.code, back = back, given = given, out = out, ended = ended, asks = asks, over = over }
  print "suite: ready\n"
  var have = 0
  loop {
    select {
      recv ends code => supervised s (try code)
      recv overs code => tell s (try code)
      recv asked ask => begin s (try ask)
      until s.deadline => end s true
      recv input message => {
        let bytes = try message
        var pos = 0
        while pos < bytes.len {
          let want = if have < 8 then 8 else 8 + int (load u32 packet 4)
          assert want <= packet.len
          let n = if want - have < bytes.len - pos then want - have else bytes.len - pos
          std.blit packet[have..have + n] bytes[pos..pos + n]
          have = have + n
          pos = pos + n
          if have >= 8 && have == 8 + int (load u32 packet 4) then {
            record s (load u32 packet 0) packet[8..have]
            have = 0
          }
        }
      }
    }
  }
}

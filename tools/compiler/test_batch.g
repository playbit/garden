-- A Garden that compiles a batch of G tests and runs them. root is its first
-- cell and speaks the agent port's own records (cell/agent.h): a PUSH brings
-- a job, a watched START of its hash launches supervise as one cell, that
-- cell's COMPLETED is the batch's status, and LOG its result. The compiler is
-- batch.g's. tools/test-batch.py is the other end.
--
-- A job is a header, then the support objects, the changes that make its
-- source from the one held here, and the tests to run. Support that the
-- worker holds already is left out. Each change is where to copy from in the
-- held source, how much, how much new text follows, and that text.
-- bytes of support objects, 0 for those held
const SUPPORT int = 0
-- bytes of the path before the source
const PATH int = 4
-- bytes of changes
const CHANGES int = 8
-- of the path and the source they make
const SIZE int = 12
const TESTS int = 16
const WORKERS int = 20
const COMPILE_SECONDS int = 24
const TEST_MS int = 28
const BUDGET_MIB int = 32
-- 1 when later jobs are changes to this source
const HOLD int = 36
-- of the path and source held, or zeros to use none
const BASE_HASH int = 40
-- of those made
const TREE_HASH int = 72
const SUPPORT_HASH int = 104
-- 16 bytes, so that no two jobs have one hash
const NONCE int = 136
-- 64 digits
const TOOLCHAIN int = 152
const HEADER int = 216
-- A test is the code and boot hashes lang found, then its name.
const WANT int = 64
const MIB int = 1048576
const OUTPUT_MAX int = 1000
-- what fold gets into a log
const LOG_MAX int = 32 * 255
-- as tools/test-batch.py has it. A channel holds no more names
const TESTS_MAX int = 96
const TREE_MAX int = 16 * 1024 * 1024
const STORE_MAX int = 48 * 1024 * 1024
const JOB_MAX int = 48 * 1024 * 1024
-- What outlives a batch, beside the source. The store has this head, an index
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
-- The held source and the store pass from batch to batch. A supervisor that
-- dies does not give them back, and the next one starts with empty ones.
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
type Ask = rec
  image cap Memory,
  size int,
  place int,
  budget int,
  ms int,
  reply wchan Ran
-- others is how many cells the test started
type Ran = rec
  index int,
  incarnation u64,
  code int,
  expired bool,
  us int,
  logged int,
  log opt cap Memory,
  others int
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
  tests arr 96 Test,
  names arr 96 batch.Name,
  count int,
  compiled int
fn equal a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}
fn say out ref buffer byte, text str = { for b in text { push out b } }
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
-- What a test's file says that it prints. False when it says nothing, or more
-- than a log keeps.
fn expected source str, name str, out ref buffer byte -> bool = {
  var path = buffer byte
  var last = 0
  for i in 0..name.len { if name[i] == 46 then last = i }
  for i in 0..last { push path (if name[i] == 46 then byte 47 else name[i]) }
  say path ".g"
  let place = find source path[0..path.len]
  if place < 0 then return false
  let start = place + 8 + int (load u32 source place)
  sys.home.versions.lines.said source[start..start + int (load u32 source (place + 4))] out && out.len > 0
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
  say out "batch: "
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
-- prefix is the digests of the support and the source.
-- An output is a Memory of the largest program's size, so let none wait.
fn build run ref Run, header str, source cap Memory, length int, disk view byte, prefix str, notes ref buffer byte = {
  let workers = int (load u32 header WORKERS)
  let seconds = int (load u32 header COMPILE_SECONDS)
  let digest = copy prefix[0..32]
  let named, wanted = channel batch.Name 96
  var missing = 0
  for i in 0..run.count {
    let name = run.names[i]
    let offset, size = lookup disk (keyed prefix name.bytes[0..name.size])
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
  try send send_tree batch.Tree { clone source, int (load u32 header PATH), length }
  let asking = spawn coro asker wanted ask
  let jobs, queue = channel batch.Request
  let answers, results = channel batch.Answer 96
  var running = arr 16 opt task int
  for i in 0..workers {
    running[i] = Some (spawn coro batch.worker (clone queue) (clone answers) seconds)
  }
  drop queue
  var keys = arr 96 arr 32 byte
  for item in prepared {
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
  if let code = status then { if code != 0 then say notes "batch: the source reader failed\n" }
  for i in 0..run.count {
    let test = run.tests[i]
    let name = run.names[i]
    if test.size > 0 then enter disk (keyed prefix name.bytes[0..name.size]) test.offset test.size
  }
}
-- The text a cell printed is the log's, if none of its 32 chunks was lost.
-- Bedrock's own words about the cell are kept apart from it. What follows
-- the notes starts a line of its own.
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
  if ran.expired then {
    test.state = FAILED
    say why "it was still running at its deadline"
  } else if test.code != 0 then {
    test.state = FAILED
    if test.code == std.cell.FAULTED then say why "faulted" else {
      say why "exited with "
      number why test.code
    }
  } else if n < 16 || load u64 page 0 != u64 chunks || load int page 8 != test.code then {
    test.state = LOST
    say why "its output is not all there"
  } else {
    if sys.home.versions.lines.same want printed[0..printed.len] then {
      test.state = PASSED
      return
    }
    test.state = FAILED
    say why "exited with 0, but its output is not what its file says"
  }
  report notes name (if test.state == LOST then "unknown" else "failed") why[0..why.len]
  say notes all[(if all.len > OUTPUT_MAX then all.len - OUTPUT_MAX else 0)..all.len]
  if all.len > 0 && all[all.len - 1] != 10 then push notes 10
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
-- Take the job's support and make its source in tree, which has the size the
-- job says. Returns false if this worker does not hold what the job builds on.
-- The client is told what is held and sends the rest. No test has started.
fn receive input str, disk view byte, held_tree view byte, tree view byte -> bool = {
  let supported = int (load u32 input SUPPORT)
  let hash = input[SUPPORT_HASH..SUPPORT_HASH + 32]
  let base = input[BASE_HASH..BASE_HASH + 32]
  let alone = equal base (arr 32 byte)
  if supported == 0 && !equal disk[HELD_SUPPORT..HELD_SUPPORT + 32] hash then return false
  if !alone && !equal disk[HELD_TREE..HELD_TREE + 32] base then return false
  var pos = HEADER
  if supported > 0 then {
    let support = input[pos..pos + supported]
    assert DATA + supported <= disk.len / 2 && equal (sha256 support) hash
    store disk COUNT (u64 0)
    std.blit disk[DATA..DATA + supported] support
    std.blit disk[HELD_SUPPORT..HELD_SUPPORT + 32] hash
    store disk SUPPORT_SIZE (u64 supported)
    store disk USED (u64 ((DATA + supported + 15) / 16 * 16))
    pos = pos + supported
  }
  if held disk USED > disk.len / 2 || held disk COUNT > ENTRIES_MAX / 2 then {
    store disk COUNT (u64 0)
    store disk USED (u64 ((DATA + held disk SUPPORT_SIZE + 15) / 16 * 16))
  }
  let old = if alone then 0 else held disk TREE_SIZE
  let end = pos + int (load u32 input CHANGES)
  var n = 0
  while pos < end {
    let from_ = int (load u32 input pos)
    let kept = int (load u32 input (pos + 4))
    let added = int (load u32 input (pos + 8))
    assert from_ + kept <= old
    std.blit tree[n..n + kept] held_tree[from_..from_ + kept]
    n = n + kept
    pos = pos + 12
    std.blit tree[n..n + added] input[pos..pos + added]
    n = n + added
    pos = pos + added
  }
  assert pos == end && n == tree.len && equal (sha256 tree) input[TREE_HASH..TREE_HASH + 32]
  if load u32 input HOLD == 1 then {
    std.blit held_tree[0..n] tree
    std.blit disk[HELD_TREE..HELD_TREE + 32] input[TREE_HASH..TREE_HASH + 32]
    store disk TREE_SIZE (u64 n)
  }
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
-- Details of what did not pass, cut to the room that the tests leave, then
-- the tests. 96 of them take 20 of the 32 lines, so they are always there.
-- Each of the two texts can leave its last line short, and a word about
-- what was cut takes the room of a third.
fn summary run ref Run, compiler str, header str, disk str, notes str, status int, times str = {
  var out = buffer byte
  say out "batch: source "
  hex out header[TREE_HASH..TREE_HASH + 32]
  say out " support "
  hex out header[SUPPORT_HASH..SUPPORT_HASH + 32]
  say out " toolchain "
  say out toolchain.DIGEST
  say out " compiler "
  hex out compiler
  say out " job "
  hex out header[NONCE..NONCE + 16]
  say out "\nbatch: tests\n"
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
  say out "batch: end "
  number out status
  push out 10
  let room = LOG_MAX - out.len - 3 * 255
  var details = buffer byte
  if notes.len > room then {
    say details notes[0..(if room > 0 then room else 0)]
    say details "\nbatch: and more\n"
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
  let source = try held_tree
  let store = try held_store
  var status = 0
  {
    let tree = try map source
    let disk = try map store
    status = work job input tree disk began
  }
  try send job.back Kept { Some source, Some store }
  exit status
}
-- Why nothing started, to a client that can do something about it.
fn decline header str, disk str, why str = {
  var out = buffer byte
  say out "batch: "
  say out why
  say out " toolchain "
  say out toolchain.DIGEST
  say out " support "
  hex out disk[HELD_SUPPORT..HELD_SUPPORT + 32]
  say out " source "
  hex out disk[HELD_TREE..HELD_TREE + 32]
  say out " job "
  hex out header[NONCE..NONCE + 16]
  push out 10
  fold out[0..out.len]
}
fn work job ref Job, input str, held_tree view byte, disk view byte, began MonoTime -> int = {
  let header = input[0..HEADER]
  if !equal header[TOOLCHAIN..HEADER] toolchain.DIGEST then {
    decline header disk "another"
    return 2
  }
  let size = int (load u32 header SIZE)
  var run = Run { count = int (load u32 header TESTS) }
  assert 0 < size && size <= TREE_MAX && 0 < run.count && run.count <= TESTS_MAX
  let source = try memcreate (batch.pages size)
  let whole = try map source
  let tree = whole[0..size]
  if !receive input disk held_tree tree then {
    decline header disk "holds"
    return 2
  }
  let limit = int (load u32 header TEST_MS)
  let budget = int (load u32 header BUDGET_MIB) * MIB
  var pos = HEADER + int (load u32 header SUPPORT) + int (load u32 header CHANGES)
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
  var prefix = buffer byte
  say prefix header[SUPPORT_HASH..SUPPORT_HASH + 32]
  say prefix header[TREE_HASH..TREE_HASH + 32]
  var notes = buffer byte
  let received = monotime ()
  build run header (clone source) size disk prefix[0..prefix.len] notes
  let compiled = monotime ()
  for i in 0..run.count {
    if run.tests[i].size > 0 then admit run i disk wants[0..wants.len] notes
    if run.tests[i].size == 0 then continue
    let name = run.names[i]
    var want = buffer byte
    if !expected tree[int (load u32 header PATH)..size] name.bytes[0..name.size] want then {
      report notes name.bytes[0..name.size] "not run" "its file does not say what it prints"
      continue
    }
    execute (clone job.runner) run.tests[i] i disk limit budget want[0..want.len] name.bytes[0..name.size] notes
  }
  var status = 0
  for i in 0..run.count {
    let state = run.tests[i].state
    if state == NOT_RUN || state == LOST then status = 2 else if state == FAILED && status == 0 then status = 1
  }
  let ended = monotime ()
  var times = buffer byte
  say times "batch: us receive "
  number times (int ((received - began) / 1us))
  say times " build "
  number times (int ((compiled - received) / 1us))
  say times " run "
  number times (int ((ended - compiled) / 1us))
  say times " compiled "
  number times run.compiled
  push times 10
  summary run job.compiler header disk notes[0..notes.len] status times[0..times.len]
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
-- How long a client that stopped sending its job keeps others from sending
-- theirs, and how long the worker stays up with nothing to do.
const SENDING Duration = 10sec
const IDLE Duration = 3600sec
const INVALID int = -1
const BUSY int = -7
const NO_BINARY int = -32
global packet arr 1048584 byte
type Target = rec cell u32, reserved u32, incarnation u64
-- when a client last sent some of a job, or a batch ended
-- a slot's incarnation when last looked at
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
  touched MonoTime,
  hash arr 32 byte,
  live bool,
  watched bool,
  target Target,
  fresh bool,
  starts arr 128 u64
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
-- A piece of a job. The one after its last names it by its hash. Several
-- clients can share the port, and the answer BUSY says that another's job is
-- on its way or running.
fn upload s ref State, payload str = {
  let total = int (load u64 payload 0)
  let offset = int (load u64 payload 8)
  let n = payload.len - 16
  if offset == 0 then {
    if s.live || s.have > 0 && monotime () - s.touched < SENDING then {
      done s PUSH BUSY
      return
    }
    s.upload = None
    s.ready = false
    s.have = 0
    if total <= 0 || total > JOB_MAX then {
      done s PUSH INVALID
      return
    }
    s.upload = memcreate (batch.pages total)
    s.total = total
  }
  var result = INVALID
  if let memory = s.upload then {
    if total == s.total && offset == s.have && offset + n <= total then {
      let bytes = try map memory
      std.blit bytes[offset..offset + n] payload[16..payload.len]
      s.have = offset + n
      s.touched = monotime ()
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
-- One batch runs at a time, so all of them use one heap and one store.
-- A client that lost its link before STARTED looks for its batch here, as
-- an ended cell has no name. Not to be found says nothing: the log is short.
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
  s.have = 0
  let opened, heap, data = std.instance.spaces s.authority "batch"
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
  print "batch: started " label " " index " " incarnation "\n"
  s.batching = Some (spawn coro watch (try child) (clone s.ended))
  emit (clone s.out) STARTED (encode s.target)
  done s START index
}
type Launch = rec
  assets opt cap Memory,
  heap opt cap Space,
  data opt cap Space,
  job opt Job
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
  if kind == PING && payload.len == 8 then emit (clone s.out) PONG payload else if kind == PUSH && payload.len > 16 then upload s payload else if kind == START && payload.len == 272 then start s payload else if kind == CELLS && payload.len == 0 then cells s else if (kind == LOG || kind == STOP || kind == FORGET) && payload.len == 16 then {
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
  s.touched = monotime ()
  select {
    recv s.given message => {
      var kept = try message
      s.tree = kept.tree
      s.store = kept.store
    }
    default => { }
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
-- What started before a batch's first test compiled for it.
fn begin s ref State, given Ask = {
  var ask = given
  var label = buffer byte
  say label "test/"
  number label ask.place
  let opened, heap, data = std.instance.spaces s.authority label[0..label.len]
  var grants = Grants { None, heap, data }
  if s.fresh then { let _ = others s }
  s.fresh = false
  s.began = monotime ()
  let index, incarnation, child = std.instance.start0 s.authority label[0..label.len] ask.image ask.size grants.assets ask.budget grants.heap grants.data
  if index < 0 then {
    try send ask.reply Ran { index = (if opened < 0 then opened else index) }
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
    while now <= was + 256 && std.instance.inspect s.authority std.instance.LOG (u64 i) now page < 0 {
      now = now + 1
    }
    if now > was + 256 then return count
    s.starts[i] = now
    count = count + int (now - was)
  }
  return count
}
-- A supervisor that was stopped is not there to hear it.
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
  sweep s
  s.deadline = None
  let reply = s.test
  s.test = None
  if let tx = reply then { let _ = send tx ran }
  if let _ = s.code then completed s
}
-- A cell that a test started can hold its own Cell and so outlive the test.
-- While tests run, the only others are this cell and the supervisor.
fn sweep s ref State = {
  var page = arr 4096 byte
  var next = u64 0
  loop {
    let n = std.instance.inspect s.authority std.instance.CELLS next 0 page
    if n <= 0 then return
    for i in 0..n {
      let index = load u32 page (i * 256)
      if index != 0 && index != s.target.cell then {
        let _ = std.instance.stop s.authority (int index) (load u64 page (i * 256 + 32))
      }
    }
    next = u64 (load u32 page ((n - 1) * 256)) + 1
  }
}
-- A batch is over when its supervisor and its test are.
fn supervised s ref State, code int = {
  s.code = Some code
  if let reply = s.test then {
    s.test = Some reply
    end s false
  } else completed s
}
-- The running test's deadline, or when a worker without a job ends itself.
fn due s ref State -> opt MonoTime = if s.live then s.deadline else Some (s.touched + IDLE)
type Rights = rec authority opt cap Instance, port opt cap Mailbox
-- A batch that was stopped can leave an ask. Its end is heard before that.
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
  var s = State { compiler = digest, authority = try authority, image = program, size = image.code, back = back, given = given, out = out, ended = ended, asks = asks, over = over, touched = monotime () }
  print "batch: ready\n"
  var have = 0
  loop {
    select {
      recv ends code => supervised s (try code)
      recv overs code => tell s (try code)
      recv asked ask => if s.live then begin s (try ask)
      until (due s) => if s.live then end s true else exit 0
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

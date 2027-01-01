-- The first cell of the compiler image. The host sends the target, the
-- support objects and a source directory once, then the names of the
-- programs. One cell reads the directory and prepares the records of each.
-- Each program compiles in a fresh cell. One that fails, faults or passes
-- its deadline costs only its own answer. A host that keeps the machine can
-- send another batch later, which shares nothing with the one before.
type Input = rec rx rchan arr byte, pos int, pending arr byte

-- The records of one program, and the target and objects that every
-- compiler cell reads in place.
type Request = rec id u32, input cap Memory, length int, support cap Memory

-- The directory's files, after the path to name them by.
type Tree = rec input cap Memory, base int, length int

-- The support is a native_request header (apps/source_native.h), then
-- the page and objects whose sizes it gives.
const HEADER int = 104

-- What the host says after a batch: E to end, or K that it has another.
const LAST byte = 69
const NEXT byte = 75

-- How long the machine waits for anything from the host. One that was kept,
-- or whose host is gone, ends by itself.
const IDLE Duration = 600sec

-- A program's full name is the first size bytes.
type Name = rec id u32, size int, bytes arr 584 byte

-- The most bytes of a refusal, as in the driver.
const REPORT int = 65536

-- A binary or a diagnostic is the first size bytes of output.
const BINARY u32 = 0
const DIAGNOSTIC u32 = 1
const END u32 = 2
type Answer = rec id u32, kind u32, size int, output cap Memory

-- Wait for more from the host. False if none came in time.
fn refill p ref Input -> bool = {
  let said = select {
    recv p.rx bytes => bytes
    until (monotime () + IDLE) => None
  }
  if let bytes = said then p.pending = bytes else return false
  p.pos = 0
  true
}

-- The port can split a frame or coalesce several in one message.
fn read p ref Input, dst view byte = {
  var n = 0
  while n < dst.len {
    if p.pos == p.pending.len then { if !refill p then panic "the host went away" }
    var take = p.pending.len - p.pos
    if take > dst.len - n then take = dst.len - n
    std.blit dst[n..n + take] p.pending[p.pos..p.pos + take]
    p.pos = p.pos + take
    n = n + take
  }
}

fn pages n int -> int = (n + 4095) / 4096 * 4096

fn receive p ref Input, n int -> cap Memory = {
  let memory = try memcreate (pages n)
  let bytes = try map memory
  read p bytes[0..n]
  memory
}

-- Runs alone in its cell. The caller reads the answer after it ends.
-- A native spawn passes no Memory in its arguments, so the job is a message.
fn compile jobs rchan Request, reply wchan Answer = {
  use sys.compiler
  let job = try recv jobs
  let input = map slice byte job.input
  let support = map slice byte job.support
  let page = HEADER + int (load u32 support 40)
  let end = page + int (load u32 support 44)
  let target = compiler.guest.descriptor support
  let request = compiler.guest.Request { root = input[0..32], records = input[32..job.length], target = target, page = support[HEADER..page], objects = support[page..end] }
  var output = try memcreate compiler.linker.PROGRAM_MAX
  let bytes = try map output
  var errors = buffer byte
  let image = compiler.guest.compile request bytes errors
  if errors.len == 0 && !image.oversized then {
    try send reply Answer { job.id, BINARY, image.size, clone output }
    return
  }
  let why = if image.oversized then "program exceeds 4 MiB" else errors[0..errors.len]
  let n = if why.len > 3900 then 3900 else why.len
  std.blit bytes[0..n] why[0..n]
  try send reply Answer { job.id, DIAGNOSTIC, n, clone output }
}

fn refuse id u32, why str -> Answer = {
  let n = if why.len > REPORT then REPORT else why.len
  var output = try memcreate (pages n)
  let bytes = try map output
  std.blit bytes[0..n] why[0..n]
  Answer { id, DIAGNOSTIC, n, clone output }
}

-- Runs alone in its cell, beside the compilers. The answers of a refused
-- directory or program go straight to the host.
type Prepared = rec refused bool, id u32, size int, output cap Memory

fn prepare trees rchan Tree, names rchan Name, reply wchan Prepared = {
  use sys.compiler
  let source = try recv trees
  let input = map slice byte source.input
  var errors = buffer byte
  var held = Name { }
  var refused = false
  var careful = false
  var again = true
  while again {
    again = false
    let started = monotime ()
    let ok = compiler.prepare.directory input[source.base..source.length] input[0..source.base] errors { tree refs =>
      tree.careful = careful
      let opened = monotime ()
      var total = 0
      var tried = 0
      loop {
        if held.size == 0 then { if let name = recv names then held = name else break }
        var why = buffer byte
        let size = compiler.prepare.closure tree refs held.bytes[0..held.size] why
        -- Programs share what was read. One that finds no room left starts
        -- a tree of its own, and then one that reads nothing on a guess.
        if size == 0 && tree.full && !(careful && tried == 0) then {
          careful = tried == 0
          again = true
          break
        }
        careful = false
        tree.careful = false
        let id = held.id
        held.size = 0
        tried = tried + 1
        if size == 0 then {
          let answer = refuse id why[0..why.len]
          try send reply Prepared { true, id, answer.size, clone answer.output }
          continue
        }
        var output = try memcreate (pages size)
        let bytes = try map output
        compiler.prepare.write tree bytes[0..size]
        total = total + size
        try send reply Prepared { false, id, size, clone output }
      }
      print "source us list " (int ((opened - started) / 1us)) " prepare and wait " (int ((monotime () - opened) / 1us)) " bytes " total "\n"
      let c = tree.counts
      print "source listed " c.listed " files " c.files " bytes " c.bytes " tokens " tree.unit.tokens.len " nodes " tree.parser.nodes.len " definitions " tree.nodes.len " walks " c.tries " retries " c.retries "\n"
    }
    refused = !ok
  }
  if !refused then return
  for name in names {
    let answer = refuse name.id errors[0..errors.len]
    try send reply Prepared { true, name.id, answer.size, clone answer.output }
  }
}

-- Pass what is prepared to the compilers and what is refused to the host.
fn forward prepared rchan Prepared, support cap Memory, jobs wchan Request, answers wchan Answer = {
  for item in prepared {
    if item.refused then try send answers Answer { item.id, DIAGNOSTIC, item.size, clone item.output } else try send jobs Request { item.id, clone item.output, item.size, clone support }
  }
}

fn run request Request, seconds int -> Answer = {
  let id = request.id
  let work, jobs = channel Request 1
  let reply, answers = channel Answer 1
  let started = spawn cell compile jobs reply
  if let child = started then {
    try send work Request { id, clone request.input, request.length, clone request.support }
    var expired = false
    let code = select {
      await child status => if let n = status then n else std.cell.STOPPED
      until (monotime () + seconds * 1sec) => {
        expired = true
        0
      }
    }
    if expired then {
      drop child
      return refuse id "the compiler cell passed its deadline"
    }
    if code == std.cell.FAULTED then return refuse id "the compiler cell faulted"
    if code == 0 then { if let answer = recv answers then return answer }
    return refuse id "the compiler cell ended without a result"
  }
  -- Bedrock was busy. A start that lacks room ends this cell and the batch.
  refuse id "the compiler cell could not start"
}

-- Returns the number of jobs it ran.
fn worker jobs rchan Request, answers wchan Answer, seconds int -> int = {
  var n = 0
  for job in jobs {
    try send answers (run job seconds)
    n = n + 1
  }
  n
}

fn put tx wchan arr byte, bytes str = {
  var pos = 0
  while pos < bytes.len {
    let end = if bytes.len - pos > 4000 then pos + 4000 else bytes.len
    try send tx (copy bytes[pos..end])
    pos = end
  }
}

-- A record is the job, a kind, a size and that many bytes. Answers
-- arrive in the order the jobs end and END follows the last.
fn writer answers rchan Answer, tx wchan arr byte = {
  var header = arr 12 byte
  for answer in answers {
    let bytes = map slice byte answer.output
    assert 0 < answer.size && answer.size <= bytes.len
    store header 0 answer.id
    store header 4 answer.kind
    store header 8 (u32 answer.size)
    put (clone tx) header
    put (clone tx) bytes[0..answer.size]
  }
  store header 4 END
  store header 8 (u32 0)
  put tx header
}

-- Whether the host has another batch. The runner drops what is still in the
-- port when the machine stops, so this also waits until the host has read
-- the last record.
fn another p ref Input -> bool = {
  if p.pos == p.pending.len then { if !refill p then return false }
  var word = arr 1 byte
  read p word
  assert word[0] == LAST || word[0] == NEXT
  word[0] == NEXT
}

fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte startup
  var stream = Input { rx = rx }
  loop {
    serve stream (clone tx)
    if !another stream then break
  }
  print "batch: done\n"
}

fn serve stream ref Input, tx wchan arr byte = {
  try send tx (copy "S")
  var header = arr 20 byte
  read stream header
  let support = int (load u32 header 0)
  let base = int (load u32 header 4)
  let length = base + int (load u32 header 8)
  let workers = int (load u32 header 12)
  let seconds = int (load u32 header 16)
  assert HEADER < support && support <= 16 * 1024 * 1024 && length <= 48 * 1024 * 1024 && 0 < workers && workers <= 16 && seconds > 0
  let shared = receive stream support
  let input = receive stream length
  let send_tree, trees = channel Tree 1
  let ask, names = channel Name 16
  let reply, prepared = channel Prepared 1
  let reader = spawn cell prepare trees names reply
  let preparer = if let child = reader then child else panic "the source reader could not start"
  try send send_tree Tree { clone input, base, length }
  let jobs, queue = channel Request
  let answers, results = channel Answer
  let done = spawn coro writer results tx
  let forwarded = spawn coro forward prepared (clone shared) jobs (clone answers)
  var running = arr 16 opt task int
  for i in 0..workers { running[i] = Some (spawn coro worker (clone queue) (clone answers) seconds) }
  drop queue
  drop answers
  loop {
    read stream header[0..8]
    let n = int (load u32 header 4)
    if n == 0 then break
    assert n <= 584
    var name = Name { id = load u32 header 0, size = n }
    read stream name.bytes[0..n]
    try send ask name
  }
  drop ask
  -- Its answers end with the cell. A fault here is no program's.
  let status = await preparer
  if let code = status then assert code == 0 else panic "the source reader failed"
  let _ = await forwarded
  let _ = await done
}

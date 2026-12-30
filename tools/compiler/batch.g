-- The first cell of the compiler image. One host connection sends the
-- target, the support objects and a source directory once, then the
-- names of the programs. One cell reads the directory and prepares the
-- records of each. Each program compiles in a fresh cell. One that fails,
-- faults or passes its deadline costs only its own answer.
type Input = rec rx rchan arr byte, pos int, pending arr byte

type Request = rec id u32, input cap Memory, length int

-- What every job shares: a native_request header without its source size
-- (apps/source_native.h), the page and objects that follow the source,
-- the path to name files by and the directory's files.
type Shared = rec input cap Memory, support int, base int, length int

const HEADER int = 104

-- A program's full name is the first size bytes.
type Name = rec id u32, size int, bytes arr 584 byte

-- The most bytes of a refusal, as in the driver.
const REPORT int = 65536

-- A binary or a diagnostic is the first size bytes of output.
const BINARY u32 = 0
const DIAGNOSTIC u32 = 1
const END u32 = 2
type Answer = rec id u32, kind u32, size int, output cap Memory

-- The port can split a frame or coalesce several in one message.
fn read p ref Input, dst view byte = {
  var n = 0
  while n < dst.len {
    if p.pos == p.pending.len then {
      p.pending = try recv p.rx
      p.pos = 0
    }
    var take = p.pending.len - p.pos
    if take > dst.len - n then take = dst.len - n
    std.blit dst[n..n + take] p.pending[p.pos..p.pos + take]
    p.pos = p.pos + take
    n = n + take
  }
}

fn pages n int -> int = (n + 4095) / 4096 * 4096

-- Runs alone in its cell. The caller reads the answer after it ends.
-- A native spawn passes no Memory in its arguments, so the job is a message.
fn compile jobs rchan Request, reply wchan Answer = {
  use sys.compiler
  let job = try recv jobs
  let input = map slice byte job.input
  let request = input[0..job.length]
  var output = try memcreate (compiler.guest.capacity request)
  let bytes = try map output
  var errors = buffer byte
  let image = compiler.guest.frozen request bytes errors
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

fn prepare shares rchan Shared, names rchan Name, reply wchan Prepared = {
  use sys.compiler
  let shared = try recv shares
  let input = map slice byte shared.input
  let support = input[HEADER..shared.support]
  let first = shared.support + shared.base
  var errors = buffer byte
  let started = monotime ()
  let ok = compiler.prepare.directory input[first..shared.length] input[shared.support..first] errors { tree =>
    let opened = monotime ()
    var total = 0
    for name in names {
      var why = buffer byte
      let size = compiler.prepare.closure tree name.bytes[0..name.size] why
      if size == 0 then {
        let answer = refuse name.id why[0..why.len]
        try send reply Prepared { true, name.id, answer.size, clone answer.output }
        continue
      }
      let length = HEADER + size + support.len
      var output = try memcreate (pages length)
      let bytes = try map output
      std.blit bytes[0..HEADER] input[0..HEADER]
      store bytes 36 (u32 size)
      compiler.prepare.write tree bytes[HEADER..HEADER + size]
      std.blit bytes[HEADER + size..length] support
      total = total + size
      try send reply Prepared { false, name.id, length, clone output }
    }
    print "source us read " (int ((opened - started) / 1us)) " prepare and wait " (int ((monotime () - opened) / 1us)) " bytes " total "\n"
  }
  if ok then return
  for name in names {
    let answer = refuse name.id errors[0..errors.len]
    try send reply Prepared { true, name.id, answer.size, clone answer.output }
  }
}

-- Pass what is prepared to the compilers and what is refused to the host.
fn forward prepared rchan Prepared, jobs wchan Request, answers wchan Answer = {
  for item in prepared {
    if item.refused then try send answers Answer { item.id, DIAGNOSTIC, item.size, clone item.output } else try send jobs Request { item.id, clone item.output, item.size }
  }
}

fn run request Request, seconds int -> Answer = {
  let id = request.id
  let work, jobs = channel Request 1
  let reply, answers = channel Answer 1
  let started = spawn cell compile jobs reply
  if let child = started then {
    try send work Request { id, clone request.input, request.length }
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

fn main startup cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte startup
  var stream = Input { rx = rx }
  try send tx (copy "S")
  var header = arr 20 byte
  read stream header
  let support = int (load u32 header 0)
  let base = int (load u32 header 4)
  let length = support + base + int (load u32 header 8)
  let workers = int (load u32 header 12)
  let seconds = int (load u32 header 16)
  assert HEADER < support && support <= 16 * 1024 * 1024 && length <= 48 * 1024 * 1024 && 0 < workers && workers <= 16 && seconds > 0
  let input = try memcreate (pages length)
  {
    let bytes = try map input
    read stream bytes[0..length]
  }
  let share, shares = channel Shared 1
  let ask, names = channel Name 16
  let reply, prepared = channel Prepared 1
  let reader = spawn cell prepare shares names reply
  let preparer = if let child = reader then child else panic "the source reader could not start"
  try send share Shared { clone input, support, base, length }
  let jobs, queue = channel Request
  let answers, results = channel Answer
  let done = spawn coro writer results tx
  let forwarded = spawn coro forward prepared jobs (clone answers)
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
  -- The runner drops what is still in the port when the machine stops.
  -- Wait until the host has read the last record.
  read stream header[0..1]
  print "batch: done\n"
}

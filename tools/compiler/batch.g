-- The first cell of the compiler image. One host connection sends the
-- support objects once and then native_request headers with their roots
-- and records. Each job compiles in a fresh cell. A job that fails,
-- faults or passes its deadline costs only its own answer.
type Input = rec rx rchan arr byte, pos int, pending arr byte

type Request = rec id u32, input cap Memory, length int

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
  var output = try memcreate 4096
  let bytes = try map output
  std.blit bytes[0..why.len] why
  Answer { id, DIAGNOSTIC, why.len, clone output }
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
  try send tx (copy "R")
  var header = arr 12 byte
  read stream header
  let size = int (load u32 header 0)
  let workers = int (load u32 header 4)
  let seconds = int (load u32 header 8)
  assert 0 < size && size <= 16 * 1024 * 1024 && 0 < workers && workers <= 16 && seconds > 0
  let memory = try memcreate (pages size)
  let support = try map memory
  read stream support[0..size]
  let jobs, queue = channel Request
  let answers, results = channel Answer
  let done = spawn coro writer results tx
  var running = arr 16 opt task int
  for i in 0..workers { running[i] = Some (spawn coro worker (clone queue) (clone answers) seconds) }
  drop queue
  drop answers
  loop {
    read stream header[0..8]
    let n = int (load u32 header 4)
    if n == 0 then break
    assert n <= 16 * 1024 * 1024
    let input = try memcreate (pages (n + size))
    {
      let bytes = try map input
      read stream bytes[0..n]
      std.blit bytes[n..n + size] support[0..size]
    }
    try send jobs Request { load u32 header 0, clone input, n + size }
  }
  drop jobs
  let _ = await done
  -- The runner drops what is still in the port when the machine stops.
  -- Wait until the host has read the last record.
  read stream header[0..1]
  print "batch: done\n"
}

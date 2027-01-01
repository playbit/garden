-- tests.llm_engine: the llm cell's engine (docs/llm_plan.md 4, step 11)
-- in the llm role's place, against tools/qwen4/q4 on the same prompts. It
-- takes init's GPU grant as sys.llm does, parses the GGUF of the model's
-- blob constant (sys.llm.MODEL), loads the model with sys.llm.engine and
-- runs each prompt of PROMPTS: its ids in chunks of up to 1,024, then 63
-- decode steps, each started before the one before it is read back,
-- greedy, so 64 ids in all, as q4 gen prints them with Q4_CHUNK=1024,
-- Q4_TOKFILE and Q4_IDS=1. The ids are printed and compared with q4's,
-- which follow each prompt in PROMPTS: the first that differs is said.
-- Then the history goes on after the answer, in larger buffers (resumes).
-- Exits 0 when every prompt's are q4's.
-- _build/garden boot -n llmstore incognito=1 offscreen=1 service=0 fs=0 gateway=1 gpu=2 llm=3 \
--   _build/apps/fs.g.bin _build/apps/gateway.g.bin _build/apps/gpu.g.bin _build/tests/llm_engine.g.bin
-- run: llm_engine: the header parsed in <ms> ms
-- run: llm_engine: loaded: <bytes> bytes uploaded in <ms> ms, <MB/s> MB/s; pipelines and buffers in <ms> ms
-- run: llm_engine: <n> ops, <n> a step, digest <64 hex>
-- run: llm_engine: prompt <k>: <n> tokens in <ms> ms, <tok/s> a second; 64 ids in <ms> ms, <tok/s> a second
-- run: llm_engine: prompt <k>: <ids>
-- run: llm_engine: prompt <k>: q4's
-- run: llm_engine: prompt <k>: went on at <n>: larger buffers in <ms> ms, 41 tokens in <ms> ms; the first <n> of 64 ids are a whole read's
-- run: llm_engine: ok

-- The prompts, each a line of ids, and after each the 64 ids q4 gen
-- printed for it: a short chat ask (89 tokens), one with the cell's
-- former blob reader in it (1,022), one with most of sys.llm.gguf
-- (2,830), which crosses position 2,050, where attention turns sparse.
const PROMPTS str = blob "CUnYvWehAxik8SriUHXkUfkiu3Tugcy7qENRh1QSjg59"

-- The ids each prompt makes.
const MAKE int = 64

-- The ids said after an answer.
const MORE int = 41

global made arr MAKE u32
global want arr MAKE u32

fn main boot rchan sys.llm.Grant = {
  var grant = try recv boot
  let tx = if let x = grant.gputx then x else return fail "no GPU's Channel"
  let rx = if let x = grant.gpurx then x else return fail "no GPU's Channel"
  let t0 = monotime ()
  sys.llm.gguf.parse ()
  print "llm_engine: the header parsed in " ((monotime () - t0) / 1ms) " ms\n"
  std.wgpu.runon tx rx { g => test g }
}

fn test g ref std.wgpu.Gpu = {
  use sys.llm.engine sys.llm
  if !engine.loadmodel g then fail "the model did not load"
  print "llm_engine: loaded: " engine.uploaded " bytes uploaded in " (engine.uploadns / 1000000) " ms, " (engine.uploaded / (engine.uploadns / 1000 + 1)) " MB/s; pipelines and buffers in " (engine.buildns / 1000000) " ms\n"
  print "llm_engine: " llm.ops.count " ops, " llm.ops.ndec " a step, digest "
  hex (llm.ops.digest ())
  print "\n"
  var line = 0
  var p = 0
  var wrong = 0
  while p < PROMPTS.len {
    let n = ids p
    p = next p
    let m = expected p
    p = next p
    line = line + 1
    if m != MAKE then fail "a prompt without q4's 64 ids"
    if !generate g line n then wrong = wrong + 1
    if !resumes g line n then wrong = wrong + 1
    engine.releasehistory g
    assert engine.capacity == 0
  }
  if !engine.quiet g then wrong = wrong + 1
  if wrong != 0 then {
    print "llm_engine: " wrong " prompts not q4's\n"
    exit 1
  }
  lastpool g
  print "llm_engine: ok\n"
}

-- Only the final pool has a positive score. Exercise the real selector at
-- the last context position without prefilling a million tokens or binding
-- a full KV cache. The other 511 picks tie and must be in index order.
fn lastpool g ref std.wgpu.Gpu = {
  use sys.llm.engine std.wgpu sys.llm sys.llm.ops std.wgpu.queue std.wgpu.compute_pass
  use std.wgpu.buffer std.wgpu.device
  let last = ops.MAX_CTX / 4 - 1
  let bytes = u64 ((last + 1) * 128 * 4)
  let usage = wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_DST
  let keys = device.createbuffer g engine.dev wgpu.BufferDescriptor { bytes, usage }
  let norm = device.createbuffer g engine.dev wgpu.BufferDescriptor { 512, usage }
  let group = engine.group g norm 512 keys bytes engine.unusedkv 4
  let one = encode (f32 1.0)
  queue.writebuffer g engine.queue keys (u64 ((last * 128 + 64) * 4)) one
  queue.writebuffer g engine.queue norm 256 one
  var query = arr 2048 byte
  store query[0..2048] 256 (f32 1.0)
  queue.writebuffer g engine.queue engine.act 0 query[0..2048]
  queue.writebuffer g engine.queue engine.ints 4 (encode (u32 (ops.MAX_CTX - 1)))
  let params = ops.Params { op = ops.OP_IDX_SEL, f0 = ops.RMS_EPS, f1 = ops.ROPE_BASE }
  queue.writebuffer g engine.queue engine.params 0 (encode params)
  let enc = device.createcommandencoder g engine.dev
  let pass = wgpu.command_encoder.begincomputepass g enc
  compute_pass.setpipeline g pass engine.pipelines[ops.PL_MAIN]
  var offset = arr 1 u32
  compute_pass.setbindgroupwith g pass 0 group offset[0..1]
  compute_pass.dispatchworkgroups g pass 1 1 1
  compute_pass.end g pass
  let read = device.createbuffer g engine.dev wgpu.BufferDescriptor { 2048, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST }
  wgpu.command_encoder.copybuffertobuffer g enc engine.ints 256 read 0 2048
  let commands = wgpu.command_encoder.finish g enc
  queue.submit g engine.queue commands
  var result = arr 2048 byte
  try buffer.mapasync g read wgpu.MAP_READ 0 2048 result[0..2048]
  assert load u32 result[0..2048] 0 == u32 last
  for i in 1..512 { assert load u32 result[0..2048] (4 * i) == u32 (i - 1) }
  buffer.unmap g read
  buffer.release g read
  wgpu.command_buffer.release g commands
  compute_pass.release g pass
  wgpu.command_encoder.release g enc
  wgpu.bind_group.release g group
  buffer.release g norm
  buffer.release g keys
  assert engine.quiet g
  print "llm_engine: selected the last pool at position " (ops.MAX_CTX - 1) "\n"
}

-- The prompt of n tokens in the history, prefilled and decoded: MAKE ids,
-- printed and compared with want; whether they are q4's.
fn generate g ref std.wgpu.Gpu, k int, n int -> bool = {
  if !sys.llm.engine.reset g (n + MAKE) then return false
  let t0 = monotime ()
  made[0] = read g 0 n
  let t1 = monotime ()
  decode g n
  let t2 = monotime ()
  let prefill = (t1 - t0) / 1us
  let decode = (t2 - t1) / 1us
  print "llm_engine: prompt " k ": " n " tokens in " (prefill / 1000) " ms, " (n * 1000000 / (prefill + 1)) " a second; " MAKE " ids in " (decode / 1000) " ms, " ((MAKE - 1) * 1000000 / (decode + 1)) " a second\n"
  print "llm_engine: prompt " k ":"
  for j in 0..MAKE { print " " made[j] }
  print "\n"
  for j in 0..MAKE {
    if made[j] != want[j] then {
      print "llm_engine: prompt " k ": FAILED: id " j " is " made[j] ", and q4's is " want[j] "\n"
      return false
    }
  }
  print "llm_engine: prompt " k ": q4's\n"
  true
}

-- The history of n tokens goes on after its answer with more of them, read
-- from the states the answer left, in larger buffers. Read whole, the same
-- ids are in other chunks, whose sums round differently, so a close choice
-- further on can be another: only the first must agree.
fn resumes g ref std.wgpu.Gpu, k int, n int -> bool = {
  use sys.llm.engine
  if !engine.reset g (n + MAKE) then return false
  made[0] = read g 0 n
  decode g n
  for j in 0..MAKE - 1 { engine.settoken (n + j) made[j] }
  for j in 0..MORE { engine.settoken (engine.held + j) (engine.token j) }
  let end = engine.held + MORE
  let t0 = monotime ()
  if !engine.room g (end + MAKE + sys.llm.ops.TC) then return false
  let t1 = monotime ()
  made[0] = read g engine.held end
  let t2 = monotime ()
  decode g end
  want = made
  if !engine.reset g (end + MAKE) then return false
  made[0] = read g 0 end
  decode g end
  var same = 0
  while same < MAKE && made[same] == want[same] { same = same + 1 }
  print "llm_engine: prompt " k ": went on at " (end - MORE) ": larger buffers in " ((t1 - t0) / 1ms) " ms, " MORE " tokens in " ((t2 - t1) / 1ms) " ms; the first " same " of " MAKE " ids are a whole read's\n"
  same > 0
}

-- Positions first to end of the history read: the token after them.
fn read g ref std.wgpu.Gpu, first int, end int -> u32 = {
  var i = first
  var x = u32 0
  while i < end {
    let c = sys.llm.ops.chunksize i (end - i)
    x = sys.llm.engine.prefill g i c
    i = i + c
  }
  x
}

-- The MAKE ids after n positions, the first of them in made.
fn decode g ref std.wgpu.Gpu, n int = {
  use sys.llm.engine
  var pos = n
  engine.start g pos
  for j in 1..MAKE {
    if j + 1 < MAKE then engine.start g (pos + 1)
    made[j] = engine.finish g (pos % 2)
    pos = pos + 1
  }
}

-- The line of ids at p of PROMPTS into the history: how many.
fn ids p int -> int = {
  var n = 0
  var v = 0
  var digits = false
  var i = p
  while i < PROMPTS.len && PROMPTS[i] != 10 {
    let c = PROMPTS[i]
    if c >= 48 && c <= 57 then {
      v = v * 10 + int c - 48
      digits = true
    } else if digits then {
      sys.llm.engine.settoken n (u32 v)
      n = n + 1
      v = 0
      digits = false
    }
    i = i + 1
  }
  if digits then {
    sys.llm.engine.settoken n (u32 v)
    n = n + 1
  }
  n
}

-- The line of ids at p into want: how many.
fn expected p int -> int = {
  var n = 0
  var v = 0
  var digits = false
  var i = p
  while i < PROMPTS.len && PROMPTS[i] != 10 {
    let c = PROMPTS[i]
    if c >= 48 && c <= 57 then {
      v = v * 10 + int c - 48
      digits = true
    } else if digits then {
      if n < MAKE then want[n] = u32 v
      n = n + 1
      v = 0
      digits = false
    }
    i = i + 1
  }
  if digits then {
    if n < MAKE then want[n] = u32 v
    n = n + 1
  }
  n
}

-- The offset after the line at p.
fn next p int -> int = {
  var i = p
  while i < PROMPTS.len && PROMPTS[i] != 10 { i = i + 1 }
  i + 1
}

fn hex b arr 32 byte = {
  var s = buffer 64 byte
  for x in b {
    push s "0123456789abcdef"[int (x >> 4)]
    push s "0123456789abcdef"[int (x & 15)]
  }
  print s
}

fn fail why str = {
  print "llm_engine: FAILED: " why "\n"
  exit 1
}

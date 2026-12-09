-- tests.llmengine: the llm cell's engine (docs/llm_plan.md 4, step 11)
-- in the llm role's place, against tools/qwen4/q4 on the same prompts. It
-- takes init's grants as sys.llm does, asks init for a session of the
-- model's blob, parses its GGUF, loads the model with sys.llm.engine and
-- runs each prompt of PROMPTS: its ids in chunks of up to 1,024, then 63
-- decode steps, each started before the one before it is read back,
-- greedy, so 64 ids in all, as q4 gen prints them with Q4_CHUNK=1024,
-- Q4_TOKFILE and Q4_IDS=1. The ids are printed and compared with q4's,
-- which follow each prompt in PROMPTS: the first that differs is said.
-- Exits 0 when every prompt's are q4's.
-- _build/garden boot -n llmstore incognito=1 offscreen=1 service=0 fs=0 gateway=1 gpu=2 llm=3 \
--   _build/apps/fs.g.bin _build/apps/gateway.bin _build/apps/gpu.bin _build/tests/llmengine.g.bin
-- run: llmengine: the blob's first range in <ms> ms, its header parsed in <ms> ms
-- run: llmengine: loaded: <bytes> bytes uploaded in <ms> ms, <MB/s> MB/s; pipelines and buffers in <ms> ms
-- run: llmengine: <n> ops, <n> a step, digest <64 hex>
-- run: llmengine: prompt <k>: <n> tokens in <ms> ms, <tok/s> a second; 64 ids in <ms> ms, <tok/s> a second
-- run: llmengine: prompt <k>: <ids>
-- run: llmengine: prompt <k>: q4's
-- run: llmengine: ok

-- The prompts, each a line of ids, and after each the 64 ids q4 gen
-- printed for it: a short chat ask (89 tokens), one with sys.llm.blob in
-- it (1,022), one with most of sys.llm.gguf (2,830), which crosses
-- position 2,050, where attention turns sparse.
const PROMPTS str = blob "8CMBJUhT7ox7sABWKANGPBUQAArRtJszYrVTYSGXUtsy"

-- The ids each prompt makes.
const MAKE int = 64

global made arr MAKE u32
global want arr MAKE u32

fn main = {
  use sys.llm
  let _, boot = endpoint llm.Grant
  var held = llm.Held { }
  var grants = 0
  while grants < 2 {
    var grant = try recv boot
    if grant.kind == llm.GRANT_GPU then {
      if let tx = grant.gputx then held.gputx = Some tx
      if let rx = grant.gpurx then held.gpurx = Some rx
      grants = grants + 1
    } else if grant.kind == llm.GRANT_MODEL then {
      if let tx = grant.asktx then held.asktx = Some tx
      if let rx = grant.askrx then held.askrx = Some rx
      grants = grants + 1
    }
  }
  let asks = if let x = held.asktx then x else return fail "no model's Channel"
  let answers = if let x = held.askrx then x else return fail "no model's Channel"
  let named, id = std.base58.decode32 llm.BLOB
  if !named then fail "the model's Blob ID is not base58"
  if !send asks llm.ModelAsk { blob = id } then fail "init took no ask"
  let s = try recv answers
  let t0 = monotime ()
  let status = llm.blob.open s
  if status != std.fs.Ok then {
    print "llmengine: FAILED: the blob's first range: status " (u32 status) ", none when init gave no session\n"
    exit 1
  }
  let t1 = monotime ()
  llm.gguf.parse ()
  print "llmengine: the blob's first range in " ((t1 - t0) / 1ms) " ms, its header parsed in " ((monotime () - t1) / 1ms) " ms\n"
  let tx = if let x = held.gputx then x else return fail "no GPU's Channel"
  let rx = if let x = held.gpurx then x else return fail "no GPU's Channel"
  std.wgpu.runon tx rx { g => test g }
}

fn test g ref std.wgpu.Gpu = {
  use sys.llm.engine sys.llm
  if !engine.loadmodel g then fail "the model did not load"
  print "llmengine: loaded: " engine.uploaded " bytes uploaded in " (engine.uploadns / 1000000) " ms, " (engine.uploaded / (engine.uploadns / 1000 + 1)) " MB/s; pipelines and buffers in " (engine.buildns / 1000000) " ms\n"
  print "llmengine: " llm.ops.count " ops, " llm.ops.ndec " a step, digest "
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
  }
  if !engine.quiet g then wrong = wrong + 1
  if wrong != 0 then {
    print "llmengine: " wrong " prompts not q4's\n"
    exit 1
  }
  print "llmengine: ok\n"
}

-- The prompt of n tokens in the history, prefilled and decoded: MAKE ids,
-- printed and compared with want; whether they are q4's.
fn generate g ref std.wgpu.Gpu, k int, n int -> bool = {
  use sys.llm.engine
  engine.reset g
  let t0 = monotime ()
  var i = 0
  var x = u32 0
  while i < n {
    let c = if n - i < sys.llm.ops.TC then n - i else sys.llm.ops.TC
    x = engine.prefill g i c
    i = i + c
  }
  let t1 = monotime ()
  made[0] = x
  var pos = n
  engine.start g pos
  for j in 1..MAKE {
    if j + 1 < MAKE then engine.start g (pos + 1)
    made[j] = engine.finish g (pos % 2)
    pos = pos + 1
  }
  let t2 = monotime ()
  let prefill = (t1 - t0) / 1us
  let decode = (t2 - t1) / 1us
  print "llmengine: prompt " k ": " n " tokens in " (prefill / 1000) " ms, " (n * 1000000 / (prefill + 1)) " a second; " MAKE " ids in " (decode / 1000) " ms, " ((MAKE - 1) * 1000000 / (decode + 1)) " a second\n"
  print "llmengine: prompt " k ":"
  for j in 0..MAKE { print " " made[j] }
  print "\n"
  for j in 0..MAKE {
    if made[j] != want[j] then {
      print "llmengine: prompt " k ": FAILED: id " j " is " made[j] ", and q4's is " want[j] "\n"
      return false
    }
  }
  print "llmengine: prompt " k ": q4's\n"
  true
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
  print "llmengine: FAILED: " why "\n"
  exit 1
}

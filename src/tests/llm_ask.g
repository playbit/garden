-- tests.llm_ask: the llm cell answering asks itself (docs/llm_plan.md 4,
-- step 11), from a client in Home's place. With home= on the line init
-- gives this program Home's grants, the llm cell's Channel among them. It
-- sends three asks at once, which the cell answers in turn: a short one
-- of Home's kind, a long one past position 2,050 whose message is more
-- than a Text record holds, and the short one again with max_tokens 8,
-- whose id is the largest a client may choose (LAST).
-- Once they are answered it asks twice more, each ask asked again (again).
-- Each answer's pieces are printed as they come, between braces, then
-- its Done: its status, the counts and the times. tools/qwen4/serve.py
-- gives the same text, counts and finish for the same conversations, at
-- the same max_tokens, thinking off.
-- _build/garden boot -n llmstore incognito=1 offscreen=1 service=0 home=0 gateway=1 gpu=2 fs=3 llm=4 \
--   _build/tests/llm_ask.g.bin _build/apps/gateway.g.bin _build/apps/gpu.g.bin _build/apps/fs.g.bin _build/apps/llm.g.bin
-- run: llm_ask: ask <id>: {<the answer's text>}
-- run: llm_ask: ask <id>: done <status>, <n> tokens read in <ms> ms, <n> written in <ms> ms, <tok/s> a second<, why>
-- run: llm_ask: ok

const SYSTEM str = "You write G, the language of the Garden operating system. Reply with one code block holding only the complete definition asked for. Names may be written in full."
const SHORT str = "In namespace demo.math, add a function clamp that limits x to the range lo to hi, using the functions larger and smaller of the namespace."

-- The third ask's id: any u32 is a client's to choose.
const LAST u32 = 0xffffffff

-- The long ask's lines: LINES of them, numbered, then its question.
const LINES int = 110

const LINE str = ": the gpu cell relays each client's frames to vzrun, which runs them on Dawn.\n"
const QUESTION str = "Add a function lines that counts the lines of the notes above in a str."

-- Fill every slot and cancel before the engine is loaded. More than a
-- channel of old Go records must leave all four slots available.
fn main = {
  use std.llm
  rebind ()
  blockedreply ()
  readywithbacklog ()
  let _, boot = endpoint std.gateway.Boot
  var first = try recv boot
  var second = try recv boot
  let out, inbox = channel std.scene.Msg
  var h = std.gateway.Home { out = out, inbox = inbox }
  if !std.gateway.optionalgrants boot (ref h) then fail "a grant of Home's that is none"
  let link = if let l = h.llm then l else return fail "no Channel to the llm cell: llm= on the line"
  var c = llm.Client { out = clone link.out }
  for round in 0..6 {
    for i in 0..4 {
      let id = u32 (100 + round * 4 + i)
      try llm.ask (ref c) id 1
      try llm.complete (ref c) id
    }
    for i in 0..4 { try llm.cancel (ref c) (u32 (100 + round * 4 + i)) }
  }
  if !llm.ask (ref c) 1 64 || !llm.text (ref c) 1 llm.System SYSTEM || !llm.text (ref c) 1 llm.User SHORT || !llm.complete (ref c) 1 then fail "the first ask"
  var long = buffer byte
  for b in "Here are notes on the GPU:\n\n" { push long b }
  for k in 0..LINES {
    push long (digit (k / 100))
    push long (digit (k / 10 % 10))
    push long (digit (k % 10))
    for b in LINE { push long b }
  }
  push long 10
  for b in QUESTION { push long b }
  if !llm.ask (ref c) 2 64 || !llm.text (ref c) 2 llm.System SYSTEM || !llm.text (ref c) 2 llm.User long[0..long.len] || !llm.complete (ref c) 2 then fail "the second ask"
  if !llm.ask (ref c) LAST 8 || !llm.text (ref c) LAST llm.System SYSTEM || !llm.text (ref c) LAST llm.User SHORT || !llm.complete (ref c) LAST then fail "the third ask"
  print "llm_ask: three asks sent; the long one's message is " long.len " bytes\n"
  var ready = false
  var done = 0
  var wrong = 0
  var open = false
  var dones = arr 10 int
  for m in link.inbox {
    let r = if let x = llm.header m then x else return fail "a record that is none"
    if r.kind == u32 llm.Ready then {
      if ready || r.id != 0 || r.size != 0 then fail "unexpected Ready"
      ready = true
    } else if r.kind == u32 llm.Piece then {
      if !open then print "llm_ask: ask " r.id ": {"
      open = true
      print (llm.payload m)
    } else if r.kind == u32 llm.Done then {
      if open then print "}\n"
      open = false
      let d = if let x = llm.done m then x else return fail "a Done that is none"
      let steps = if d.tokens > 0 then d.tokens - 1 else 0
      print "llm_ask: ask " r.id ": done " (u32 d.status) ", " d.prompttokens " tokens read in " (d.promptus / 1000) " ms, " d.tokens " written in " (d.answerus / 1000) " ms, " (u64 steps * 1000000 / (d.answerus + 1)) " a second"
      if (llm.why m).len > 0 then print ", " (llm.why m)
      print "\n"
      let k = if r.id == LAST then 3 else int r.id
      let want = if k >= 3 then llm.Length else llm.Stop
      if k == 9 then {
        if d.status != llm.Length || d.tokens != 1 then wrong = wrong + 1
      } else if k == 8 then {
        if d.status != llm.Failed || d.tokens != 0 || !sys.llm.tok.same (llm.why m) "one tokenizer word exceeds 256 KiB" then wrong = wrong + 1
      } else if k == 7 then {
        if d.status != llm.Failed || d.tokens != 0 || d.prompttokens != u32 sys.llm.ops.MAX_CTX || !sys.llm.tok.same (llm.why m) "the prompt has at least 1,048,576 tokens and leaves no room to reply" then wrong = wrong + 1
      } else if k == 6 then {
        if d.status != llm.Length || d.tokens != 1 || d.prompttokens <= 8192 then wrong = wrong + 1
      } else if d.status != want || k >= 3 && d.tokens != 8 || k == 0 || k > 5 then wrong = wrong + 1
      if k > 0 && k <= 9 then dones[k] = dones[k] + 1
      done = done + 1
      if done == 3 then again (ref c)
      if done == 5 then {
        try llm.ask (ref c) 6 1
        for _ in 0..4 { try llm.text (ref c) 6 llm.User long[0..long.len] }
        try llm.complete (ref c) 6
      }
      if done == 6 then {
        var digits = buffer byte
        for _ in 0..sys.llm.ops.MAX_CTX { push digits 48 }
        try llm.ask (ref c) 7 1
        try llm.text (ref c) 7 llm.User digits[0..digits.len]
        try llm.complete (ref c) 7
      }
      if done == 7 then {
        var word = buffer byte
        for _ in 0..sys.llm.CONVERSATION_MAX { push word 97 }
        try llm.ask (ref c) 8 1
        try llm.text (ref c) 8 llm.User word[0..word.len]
        try llm.complete (ref c) 8
      }
      if done == 8 then {
        try llm.ask (ref c) 9 1
        try llm.text (ref c) 9 llm.User SHORT
        try llm.complete (ref c) 9
      }
      if done == 9 then break
    }
  }
  if !ready then fail "no Ready from the loaded engine"
  if wrong != 0 then fail "an answer of another status or length"
  for k in 1..10 { if dones[k] != 1 then fail "an ask answered other than once" }
  print "llm_ask: ok\n"
  drop first
  drop second
}

-- Replace a live client with unread controls while the cell also owns a
-- GPU-sized event queue. The old wire closes each time and the new one
-- receives Ready. Queued local traffic must fit the cell's channel arena.
fn rebind = {
  use sys.llm std.scene
  let gpu, events = channel scene.Msg 16
  try send gpu (copy "gpu")
  var links = llm.Links { }
  let initial, empty = channel scene.Msg
  drop initial
  var previous = empty
  for _ in 0..32 {
    let out, inbox = channel scene.Msg 1
    try send out (copy "prior")
    llm.bindclient (ref links) out
    llm.readyclient (ref links)
    yield ()
    for _ in previous { }
    previous = inbox
  }
  assert llm.tok.same (try recv previous) "prior"
  let ready = try std.llm.header (try recv previous)
  assert ready.kind == u32 std.llm.Ready
  assert llm.tok.same (try recv events) "gpu"
}

-- A client can cancel while the engine is waiting for it to take a reply.
-- The engine must be able to finish before the client reads the old record.
-- Let the first delivery actually wait at send. Later iterations
-- also exercise cancellation before the worker gets to run.
fn blockedreply = {
  use sys.llm
  let out, inbox = channel std.scene.Msg 1
  try send out (copy "prior")
  var links = llm.Links { }
  llm.bindclient (ref links) out
  if let wire = links.client then {
    try send wire (copy "in flight")
    links.client = Some wire
  } else fail "client has no writer"
  for i in 0..24 {
    llm.outs[0] = llm.Out { used = true, client = 10, serial = u64 (i + 1) }
    let job = if let j = llm.nextjob (ref links) then j else {
      fail "no job"
      return
    }
    let report, finished = channel bool 1
    let task = spawn coro blockedworker job report
    yield ()
    let slot = ref llm.outs[0]
    if let parked = slot.delivery then slot.delivery = Some parked else fail "send did not park"
    if i == 0 then yield ()
    if i == 0 then llm.asked (ref links) (encode std.llm.AskRecord { magic = std.llm.MAGIC, kind = std.llm.Ask, id = 12, size = 8, maxtokens = 0 })
    llm.asked (ref links) (encode std.llm.Header { magic = std.llm.MAGIC, kind = u32 std.llm.Cancel, id = 10 })
    llm.outs[0] = llm.Out { used = true, client = 11, serial = 45 }
    select {
      recv finished sent => assert !try sent
      until (monotime () + 1000ms) => fail "cancel left a blocked sender"
    }
    let _ = await task
    assert llm.outs[0].serial == 45
  }
  assert llm.tok.same (try recv inbox) "prior"
  assert llm.tok.same (try recv inbox) "in flight"
  let refused = try recv inbox
  assert (try std.llm.header refused).id == 12 && (try std.llm.done refused).status == std.llm.Failed
  llm.outs[1] = llm.Out { }
  llm.outs[0] = llm.Out { }
}

fn blockedworker job sys.llm.Job, report wchan bool -> int = {
  var j = job
  let sent = sys.llm.deliver (ref j) "blocked"
  try send report sent
  0
}

-- A client may have replies buffered before model loading finishes.
fn readywithbacklog = {
  let out, inbox = channel std.scene.Msg 1
  try send out (copy "prior")
  var links = sys.llm.Links { }
  sys.llm.bindclient (ref links) out
  sys.llm.readyclient (ref links)
  yield ()
  let prior = try recv inbox
  assert prior.len == 5
  let ready = try std.llm.header (try recv inbox)
  assert ready.kind == u32 std.llm.Ready && ready.size == 0 && ready.id == 0
}

-- Asks 4 and 5, each of the short one at max_tokens 8, and each asked
-- again: 4 before its Go, which forgets the first, and 5 after it, which
-- ends the first without its Done. Each is answered once.
fn again c ref std.llm.Client = {
  use std.llm
  if !llm.ask c 4 8 || !llm.text c 4 llm.System SYSTEM || !llm.ask c 4 8 || !llm.text c 4 llm.System SYSTEM || !llm.text c 4 llm.User SHORT || !llm.complete c 4 then fail "the fourth ask"
  if !llm.ask c 5 8 || !llm.text c 5 llm.System SYSTEM || !llm.text c 5 llm.User SHORT || !llm.complete c 5 then fail "the fifth ask"
  if !llm.ask c 5 8 || !llm.text c 5 llm.System SYSTEM || !llm.text c 5 llm.User SHORT || !llm.complete c 5 then fail "the fifth ask again"
  print "llm_ask: asks 4 and 5 sent, each asked again\n"
}

fn fail why str = {
  print "llm_ask: FAILED: " why "\n"
  exit 1
}

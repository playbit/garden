-- The llm cell: text generation for Garden's programs, Home's threads
-- first (docs/llm_plan.md). A client asks with std.llm's records on the
-- Channel init gives it. The cell keeps each ask's conversation until its
-- Go, then hands it to the engine, a coroutine that runs the asks in turn
-- on the GPU (sys.llm.engine): the conversation is rendered and made
-- tokens by sys.llm.chat, prefilled, and decoded greedily, each token's
-- text sent to the client as a Piece as it is made, and a Done ends the
-- answer with its counts and times. The engine loads the model when init
-- has granted the GPU, at the cell's start: until it has, asks wait.

-- The model: the GGUF of Qwen4-35B-A3B with the G LoRA (tools/qwen4),
-- 33.5 GB, a public blob put with garden blob put. Its bytes are mapped
-- for the cell's life and read where they lie, a block loaded at its
-- first read (docs/file_system.md, "Mapping a whole body"). Init starts
-- no llm cell when the store has no such blob, and Home's threads go to
-- the outside agent (apps/init.c, start_llm).
const MODEL str = blob "F5xuatwrLTZfoVY2smFfYGHEoA354UKzxfdhDBNi7zcK"

-- Asks a client may have out (LLM_ASKS_MAX), a conversation's bytes at
-- most (LLM_CONVERSATION_MAX) and its messages (LLM_MESSAGES_MAX).
const ASKS int = 4

const CONVERSATION_MAX int = 8388608
const MESSAGES_MAX int = 8192

-- The time to generate a reply, after prefilling its conversation.
const DEADLINE Duration = 15minute

-- Init's grants (apps/init.c, struct llm_grant), each with the ends of a
-- Channel in the slots of its kind: a client's Channel (tx, rx), which a
-- later one replaces, as after Home's restart; and the Channel to the gpu
-- cell (gputx, gpurx).
const GRANT_CLIENT int = 1

const GRANT_GPU int = 2

type Grant = rec
  kind int,
  tx opt wchan std.scene.Msg,
  rx opt rchan std.scene.Msg,
  gputx opt wchan std.wgpu.Note,
  gpurx opt rchan std.wgpu.Note

-- A place holds the client's id, reply budget and conversation. Serial
-- is zero during assembly and gives ready asks their Go order. A refused ask keeps its place
-- until its Go, so that its records are passed over and not taken for a
-- new ask's.
type Out = rec
  used bool,
  refused bool,
  client u32,
  serial u64,
  maxtokens u32,
  bytes int,
  messages int,
  delivery opt task int

-- A message of an ask's conversation: its role, and where its text lies
-- in the ask's part of texts.
type Message = rec role u32, start int, len int

-- An ask the engine runs: its place, its serial, and a clone of the end
-- the client is sent its answer on.
type Job = rec place int, serial u64, out wchan std.scene.Msg

-- The client receives replies, and the engine receives a wake on Go.
type Links = rec
  client opt wchan std.scene.Msg,
  queue opt wchan int,
  control opt wchan std.scene.Msg,
  writer opt task int,
  controlwriter opt task int,
  reader opt task int

global outs arr ASKS Out

const TEXT_BYTES int = ASKS * CONVERSATION_MAX
const MESSAGE_SLOTS int = ASKS * MESSAGES_MAX

global texts arr TEXT_BYTES byte
global messages arr MESSAGE_SLOTS Message
global serial u64
global links Links
global loaded bool

-- The coroutines that read the client and run the engine, and the
-- engine's wake channel until the engine starts (jobs).
type Tasks = rec engine opt task int, jobs opt rchan int

-- The grants on the boot endpoint, and the client's records. Each client's
-- records come on a channel of their own, so that a new client's grant
-- drops what still waits of the one before it.
fn main = {
  let _, boot = endpoint Grant
  let _, unasked = channel std.scene.Msg
  var clientrx = unasked
  let queue, jobs = channel int 1
  var tasks = Tasks { jobs = Some jobs }
  let l = ref links
  l.queue = Some queue
  loop {
    select {
      recv boot g => {
        var grant = g
        match grant.kind {
          GRANT_GPU => {
            if let tx = grant.gputx then if let rx = grant.gpurx then if let j = tasks.jobs then tasks.engine = Some (spawn coro serve tx rx j)
          }
          GRANT_CLIENT => if let tx = grant.tx then if let rx = grant.rx then {
            l.reader = None
            let fromclient, records = channel std.scene.Msg
            clientrx = records
            for i in 0..ASKS { outs[i] = Out { } }
            bindclient l tx
            if loaded then readyclient l
            l.reader = Some (spawn coro forward rx fromclient)
          }
          _ => { }
        }
      }
      recv clientrx m => if let client = l.client then {
        l.client = Some client
        asked l m
      }
    }
  }
}

-- A client's messages, each a record, to this cell's loop.
fn forward inbox rchan std.scene.Msg, out wchan std.scene.Msg -> int = {
  for m in inbox { if !send out m then return 0 }
  0
}

-- One writer owns the wire end. An abandoned Piece can already be on
-- the wire, but cancellation cannot pile up pending remote sends. Engine
-- deliveries wait on a local rendezvous and refusals have a bounded FIFO
-- so that the input loop remains available to a client sending Cancel.
fn bindclient l ref Links, out wchan std.scene.Msg = {
  l.client = None
  l.control = None
  l.controlwriter = None
  l.writer = None
  yield ()
  let wire, pending = channel std.scene.Msg
  l.writer = Some (spawn coro forward pending out)
  l.client = Some (clone wire)
  let tx, rx = channel std.scene.Msg 8
  l.control = Some tx
  l.controlwriter = Some (spawn coro forward rx wire)
}

fn readyclient l ref Links = tellclient l (encode std.llm.Header { magic = std.llm.MAGIC, kind = u32 std.llm.Ready })

fn tellclient l ref Links, reply std.scene.Msg = if let tx = l.control then {
  let accepted = select {
    send tx reply => true
    default => false
  }
  if accepted then l.control = Some tx else {
    print "sys.llm: closing client with unread control replies\n"
    l.client = None
    l.controlwriter = None
    l.writer = None
    l.reader = None
    for i in 0..ASKS { outs[i] = Out { } }
  }
}

-- A client's record. An Ask takes a place; a Text adds to its
-- conversation; a Go hands it to the engine, behind the asks before it.
-- What is not a record of a client's is passed over, and so is what comes
-- for an ask after its Go. An ask asked again before its Go is forgotten
-- at once; one asked again after its Go is invalidated by serial, so its
-- place is immediately available.
fn asked l ref Links, m str = {
  use std.llm
  let h = if let x = llm.header m then x else return
  var i = place h.id
  if h.kind == u32 llm.Cancel then {
    if m.len == 16 && i >= 0 then outs[i] = Out { }
    return
  }
  if h.kind == u32 llm.Ask then {
    if m.len != 24 then return
    if i >= 0 then outs[i] = Out { }
    let free = freeplace ()
    if free < 0 then return answer l h.id llm.Busy "this client has 4 asks out"
    outs[free] = Out { used = true, client = h.id, maxtokens = load u32 m 16 }
    if outs[free].maxtokens == 0 || outs[free].maxtokens > llm.TOKENS_MAX then {
      outs[free].refused = true
      return answer l h.id llm.Failed "max_tokens is 1 to 8192"
    }
    return
  }
  if i < 0 || outs[i].serial != 0 then return
  if outs[i].refused then {
    if h.kind == u32 llm.Go then outs[i] = Out { }
    return
  }
  if h.kind == u32 llm.Text then {
    if m.len < 24 then return
    let o = ref outs[i]
    let text = m[24..m.len]
    if o.bytes + text.len > CONVERSATION_MAX then {
      o.refused = true
      return answer l h.id llm.Failed "the conversation is past 8 MiB"
    }
    if load u32 m 20 & llm.FIRST != 0 || o.messages == 0 then {
      if o.messages == MESSAGES_MAX then {
        o.refused = true
        return answer l h.id llm.Failed "the conversation has more than 8192 messages"
      }
      messages[i * MESSAGES_MAX + o.messages] = Message { load u32 m 16, o.bytes, 0 }
      o.messages = o.messages + 1
    }
    let base = i * CONVERSATION_MAX + o.bytes
    for k in 0..text.len { texts[base + k] = text[k] }
    o.bytes = o.bytes + text.len
    messages[i * MESSAGES_MAX + o.messages - 1].len = messages[i * MESSAGES_MAX + o.messages - 1].len + text.len
    return
  }
  if h.kind != u32 llm.Go then return
  if let q = l.queue then {
    let wake = clone q
    l.queue = Some q
    serial = serial + 1
    outs[i].serial = serial
    select {
      send wake 1 => { }
      default => { }
    }
  }
}

-- Go order lives in the admission slots. A wake covers every ready slot,
-- including when the client cancelled and reused a slot before the engine ran.
fn nextjob l ref Links -> opt Job = {
  var k = -1
  for i in 0..ASKS {
    if outs[i].serial != 0 && (k < 0 || outs[i].serial < outs[k].serial) then k = i
  }
  if k >= 0 then if let client = l.client then {
    let out = clone client
    l.client = Some client
    return Some Job { k, outs[k].serial, out }
  }
  None
}

fn place id u32 -> int = {
  for i in 0..ASKS { if outs[i].used && outs[i].client == id then return i }
  -1
}

-- A place no ask holds; -1 when there is none.
fn freeplace -> int = {
  for i in 0..ASKS { if !outs[i].used then return i }
  -1
}

-- A Done of this cell's own, to the client.
fn answer l ref Links, id u32, status std.llm.Status, why str = tellclient l (done id { status = status } why)

-- A Done record: its fields, then why.
fn done id u32, fields std.llm.Outcome, why str -> arr byte = {
  var r = buffer 512 byte
  let head = encode std.llm.Header { magic = std.llm.MAGIC, kind = u32 std.llm.Done, id = id, size = u32 (32 + why.len) }
  let f = encode fields
  for x in head { push r x }
  for x in f { push r x }
  for x in why { if r.len < 512 then push r x }
  copy r[0..r.len]
}

-- The engine: the model's header read, its tokenizer made and the model
-- loaded, then each ask the loop hands it, in turn. A header or a
-- vocabulary the readers refuse ends the cell, with why or at a read's
-- bounds check (sys.llm.gguf, sys.llm.tok). A conversation is made tokens by a coroutine of its own
-- (render), outside the GPU's block, in which the tokenizer's growing
-- tables could not shrink.
fn serve gputx wchan std.wgpu.Note, gpurx rchan std.wgpu.Note, jobs rchan int -> int = {
  let t0 = monotime ()
  gguf.parse ()
  tok.load ()
  print "sys.llm: the model's header read and its tokenizer made in " ((monotime () - t0) / 1ms) " ms\n"
  let tx, asks = channel u64 1
  let counts, rx = channel int 1
  let renderer = spawn coro render asks counts
  var p = Pipe { tx, rx }
  std.wgpu.runon gputx gpurx { g =>
    let t1 = monotime ()
    if engine.loadmodel g then {
      loaded = true
      readyclient (ref links)
      print "sys.llm: the model loaded in " ((monotime () - t1) / 1ms) " ms: " engine.uploaded " bytes, " (engine.uploaded / (engine.uploadns / 1000 + 1)) " MB/s\n"
      for _ in jobs {
        loop {
          let job = if let j = nextjob (ref links) then j else break
          run g job (ref p)
          engine.releasehistory g
        }
      }
    }
  }
  drop renderer
  quit "the model did not load on the GPU, or the GPU's Channel ended"
  0
}

-- The engine cannot run: why to the log, and the cell ended, so that init
-- takes the llm role as gone (apps/init.c, role_ended) and Home, whose
-- Channel closes, leaves its threads to the outside agent (sys.home.llm,
-- gone).
fn quit why str = {
  print "sys.llm: " why "\n"
  exit 1
}

-- Whether the ask of a job, at its place with its serial, is still the
-- client's: not ended, replaced or asked again.
fn mine k int, serial u64 -> bool = outs[k].used && outs[k].serial == serial && !outs[k].refused

-- A job can finish sending after its slot has been reused. Free it only
-- while the serial still identifies this ask.
fn release k int, serial u64 = {
  if outs[k].used && outs[k].serial == serial then outs[k] = Out { }
}

-- The ends of render's: a place to make tokens of, and their count.
type Pipe = rec asks wchan u64, counts rchan int

-- Each ask's conversation whose place comes made tokens: their count, -1
-- for a role that is none of std.llm's (sys.llm.chat).
fn render asks rchan u64, counts wchan int -> int = {
  for id in asks {
    var n = -1
    for k in 0..ASKS { if mine k id then n = tokens k }
    if !send counts n then return 0
  }
  0
}

-- The ids of the conversation being made.
global prompt buffer i32

-- The conversation at place k in the history (sys.llm.engine.settoken),
-- up to the context: its tokens, -1 for an invalid role, -2 for an oversized word.
fn tokens k int -> int = {
  trim prompt
  chat.start (ref prompt)
  for m in 0..outs[k].messages {
    let msg = messages[k * MESSAGES_MAX + m]
    let base = k * CONVERSATION_MAX + msg.start
    let role = if let r = decode std.llm.Role (encode msg.role) then r else return -1
    let ok = chat.message role texts[base..base + msg.len] (ref prompt)
    if prompt.len >= ops.MAX_CTX then return prompt.len
    if !ok then return -2
  }
  chat.prompt (ref prompt)
  let n = prompt.len
  if n < ops.MAX_CTX then { for i in 0..n { engine.settoken i (u32 prompt[i]) } }
  n
}

-- The ask of a job: its conversation's ids prefilled, and the answer
-- decoded greedily (q4.c, serve and decode): each token's text a Piece,
-- then the Done, Stop at an end-of-generation token, Length at max_tokens
-- or the context's end, Failed past the deadline. A step is started
-- before the one before it is read back. An ask that stops being the
-- client's, or whose client takes no record, ends without more.
fn run g ref std.wgpu.Gpu, job Job, p ref Pipe = {
  use std.llm
  var j = job
  if !mine j.place j.serial then return release j.place j.serial
  let k = j.place
  let id = outs[k].client
  if !send p.asks j.serial then return finish (ref j) llm.Failed "the tokenizer is gone" 0 0 0 0
  let n = if let x = recv p.counts then x else -1
  if !mine k j.serial then return release k j.serial
  if n == -2 then return finish (ref j) llm.Failed "one tokenizer word exceeds 256 KiB" 0 0 0 0
  if n < 0 then return finish (ref j) llm.Failed "a role is system, user or assistant" 0 0 0 0
  if n >= ops.MAX_CTX then return finish (ref j) llm.Failed "the prompt has at least 1,048,576 tokens and leaves no room to reply" ops.MAX_CTX 0 0 0
  let t0 = monotime ()
  let most = if int outs[k].maxtokens < ops.MAX_CTX - n then int outs[k].maxtokens else ops.MAX_CTX - n
  if !engine.reset g (n + most) then return finish (ref j) llm.Failed "the GPU could not allocate the requested context" n 0 0 0
  if !mine k j.serial then return
  var i = 0
  var x = u32 0
  while i < n {
    let c = ops.chunksize i (n - i)
    x = engine.prefill g i c
    i = i + c
    if !mine j.place j.serial then return release j.place j.serial
  }
  let t1 = monotime ()
  let deadline = t1 + DEADLINE
  var made = 1
  var pos = n
  if !piece (ref j) id x then return
  if !tok.eog (i32 x) && made < most then engine.start g pos
  while !tok.eog (i32 x) && made < most {
    if made + 1 < most then engine.start g (pos + 1)
    x = engine.finish g (pos % 2)
    pos = pos + 1
    made = made + 1
    if !mine j.place j.serial then return release j.place j.serial
    if !piece (ref j) id x then return
    if monotime () > deadline then return finish (ref j) llm.Failed "the reply took past 15 minutes" n made ((t1 - t0) / 1us) ((monotime () - t1) / 1us)
  }
  let _ = engine.quiet g
  finish (ref j) (if tok.eog (i32 x) then llm.Stop else llm.Length) "" n made ((t1 - t0) / 1us) ((monotime () - t1) / 1us)
}

-- A token's text to the client as a Piece, unless it has none: whether the
-- client took it.
fn piece j ref Job, id u32, x u32 -> bool = {
  let text = tok.piece (i32 x)
  if text.len == 0 then return true
  var off = 0
  while off < text.len {
    use std.llm
    let n = if text.len - off < llm.RECORD_MAX - 16 then text.len - off else llm.RECORD_MAX - 16
    var r = buffer llm.RECORD_MAX byte
    let head = encode llm.Header { magic = llm.MAGIC, kind = u32 llm.Piece, id = id, size = u32 n }
    for b in head { push r b }
    for b in text[off..off + n] { push r b }
    if !deliver j r[0..r.len] then {
      release j.place j.serial
      return false
    }
    off = off + n
  }
  true
}

-- The Done of a job's ask, and its place freed.
fn finish j ref Job, status std.llm.Status, why str, prompttokens int, tokens int, promptus int, answerus int = {
  if !mine j.place j.serial then return release j.place j.serial
  let fields = std.llm.Outcome { status = status, prompttokens = u32 prompttokens, tokens = u32 tokens, promptus = u64 promptus, answerus = u64 answerus }
  let _ = deliver j (done outs[j.place].client fields why)
  release j.place j.serial
}

-- When the reply channel fills, the slot owns the parked sender. Clearing
-- the slot cancels the send and wakes the engine even if the client no
-- longer reads. The ordinary buffered send needs no worker.
fn deliver j ref Job, record str -> bool = {
  if !mine j.place j.serial then return false
  if select {
    send j.out (copy record) => true
    default => false
  } then return true
  let ack, sent = channel bool 1
  outs[j.place].delivery = Some (spawn coro waitdelivery (clone j.out) (copy record) ack)
  let ok = if let r = recv sent then r else false
  if !mine j.place j.serial then return false
  outs[j.place].delivery = None
  ok
}

fn waitdelivery out wchan std.scene.Msg, record std.scene.Msg, ack wchan bool -> int = {
  let ok = send out record
  let _ = send ack ok
  0
}

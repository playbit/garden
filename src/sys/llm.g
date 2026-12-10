-- The llm cell: text generation for Garden's programs, Home's threads
-- first (docs/llm_plan.md). A client asks with std.llm's records on the
-- Channel init gives it. The cell keeps each ask's conversation until its
-- Go, then hands it to the engine, a coroutine that runs the asks in turn
-- on the GPU (sys.llm.engine): the conversation is rendered and made
-- tokens by sys.llm.chat, prefilled, and decoded greedily, each token's
-- text sent to the client as a Piece as it is made, and a Done ends the
-- answer with its counts and times. The engine loads the model when init
-- has granted the GPU and the model's Channel, at the cell's start: until
-- it has, asks wait, and once it has failed, each is answered Failed with
-- why.

-- The model's blob: its Blob ID, the GGUF of Qwen4-35B-A3B with the G
-- LoRA (tools/qwen4), a public blob put with garden blob put, which this
-- cell asks init for a session of. A blob constant would map it at the
-- cell's start, which its 33.5 GB does not fit (docs/llm_plan.md).
const BLOB str = "F5xuatwrLTZfoVY2smFfYGHEoA354UKzxfdhDBNi7zcK"

-- Asks a client may have out (LLM_ASKS_MAX), a conversation's bytes at
-- most (LLM_CONVERSATION_MAX) and its messages (LLM_MESSAGES_MAX).
const ASKS int = 4

const CONVERSATION_MAX int = 262144
const MESSAGES_MAX int = 64

-- The time an ask may take from the start of its prefill.
const DEADLINE Duration = 15minute

-- Init's grants (apps/init.c, struct llm_grant), each with the ends of a
-- Channel in the slots of its kind: a client's Channel (tx, rx), which a
-- later one replaces, as after Home's restart; the Channel to the gpu cell
-- (gputx, gpurx); and the Channel on which this cell asks init for a
-- session of its model's blob (asktx, askrx).
const GRANT_CLIENT int = 1

const GRANT_GPU int = 2
const GRANT_MODEL int = 3

type Grant = rec
  kind int,
  tx opt wchan std.scene.Msg,
  rx opt rchan std.scene.Msg,
  gputx opt wchan std.wgpu.Note,
  gpurx opt rchan std.wgpu.Note,
  asktx opt wchan ModelAsk,
  askrx opt rchan std.fs.Session

-- An ask for a session of a blob (struct llm_model_ask): its Blob ID.
-- Init answers with a std.fs.Session of that blob alone, read-only, with
-- no ends when it gives none.
type ModelAsk = rec blob arr 32 byte

-- An ask out: the client's id and this cell's number for it (serial);
-- its max_tokens; whether its Go came (ready) and the engine has it; its
-- conversation's bytes and messages so far. A refused ask keeps its place
-- until its Go, so that its records are passed over and not taken for a
-- new ask's.
type Out = rec
  used bool,
  refused bool,
  ready bool,
  client u32,
  serial u32,
  maxtokens u32,
  bytes int,
  messages int

-- A message of an ask's conversation: its role, and where its text lies
-- in the ask's part of texts.
type Message = rec role u32, start int, len int

-- An ask the engine runs: its place, its serial, and a clone of the end
-- the client is sent its answer on.
type Job = rec place int, serial u32, out wchan std.scene.Msg

-- The ends of the gpu cell's Channel and of the model's, held until the
-- engine takes them, once both have come (gpu, model).
type Held = rec
  gputx opt wchan std.wgpu.Note,
  gpurx opt rchan std.wgpu.Note,
  asktx opt wchan ModelAsk,
  askrx opt rchan std.fs.Session,
  jobs opt rchan Job,
  gpu bool,
  model bool,
  started bool

-- The ends this cell sends on: the client's, and the engine's queue of
-- asks.
type Links = rec client opt wchan std.scene.Msg, queue opt wchan Job

global outs arr ASKS Out
global texts arr 1048576 byte
global messages arr 256 Message
global serial u32
global links Links

-- The coroutines that read the client and run the engine.
type Tasks = rec reader opt task int, engine opt task int

-- The grants on the boot endpoint, and the client's records. Each client's
-- records come on a channel of their own, so that a new client's grant
-- drops what still waits of the one before it.
fn main = {
  let _, boot = endpoint Grant
  let _, unasked = channel std.scene.Msg 16
  var clientrx = unasked
  let queue, jobs = channel Job 16
  var tasks = Tasks { }
  var held = Held { jobs = Some jobs }
  let l = ref links
  l.queue = Some queue
  loop {
    select {
      recv boot g => {
        var grant = g
        match grant.kind {
          GRANT_GPU => {
            if let tx = grant.gputx then held.gputx = Some tx
            if let rx = grant.gpurx then held.gpurx = Some rx
            held.gpu = true
          }
          GRANT_MODEL => {
            if let tx = grant.asktx then held.asktx = Some tx
            if let rx = grant.askrx then held.askrx = Some rx
            held.model = true
          }
          GRANT_CLIENT => if let tx = grant.tx then if let rx = grant.rx then {
            tasks.reader = None
            let fromclient, records = channel std.scene.Msg 16
            clientrx = records
            l.client = Some tx
            for i in 0..ASKS { outs[i] = Out { } }
            tasks.reader = Some (spawn coro forward rx fromclient)
          }
          _ => { }
        }
        if held.gpu && held.model && !held.started then {
          held.started = true
          if let a = held.gputx then if let b = held.gpurx then if let c = held.asktx then if let d = held.askrx then if let e = held.jobs then tasks.engine = Some (spawn coro serve a b c d e)
        }
      }
      recv clientrx m => asked l m
    }
  }
}

-- A client's messages, each a record, to this cell's loop.
fn forward inbox rchan std.scene.Msg, out wchan std.scene.Msg -> int = {
  for m in inbox { if !send out m then return 0 }
  0
}

-- A client's record. An Ask takes a place; a Text adds to its
-- conversation; a Go hands it to the engine, behind the asks before it.
-- What is not a record of a client's is passed over, and so is what comes
-- for an ask after its Go. An ask asked again before its Go is forgotten
-- at once; one asked again after it is ended without its Done, and its
-- place freed when the engine comes to it (release).
fn asked l ref Links, m str = {
  use std.llm
  let h = if let x = llm.header m then x else return
  var i = place h.id
  if h.kind == u32 llm.Ask then {
    if m.len != 24 then return
    if i >= 0 then if outs[i].ready then outs[i].refused = true else outs[i] = Out { }
    let free = freeplace ()
    if free < 0 then return answer l h.id llm.Busy "this client has 4 asks out"
    serial = serial + 1
    outs[free] = Out { used = true, client = h.id, serial = serial, maxtokens = load u32 m 16 }
    if outs[free].maxtokens == 0 || outs[free].maxtokens > llm.TOKENS_MAX then {
      outs[free].refused = true
      return answer l h.id llm.Failed "max_tokens is 1 to 8192"
    }
    return
  }
  if i < 0 || outs[i].ready then return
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
      return answer l h.id llm.Failed "the conversation is past 262144 bytes"
    }
    if load u32 m 20 & llm.FIRST != 0 || o.messages == 0 then {
      if o.messages == MESSAGES_MAX then {
        o.refused = true
        return answer l h.id llm.Failed "the conversation has more than 64 messages"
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
  if let end = l.client then if let q = l.queue then {
    let out = clone end
    l.client = Some end
    let queue = clone q
    l.queue = Some q
    outs[i].ready = true
    if !send queue Job { i, outs[i].serial, out } then outs[i] = Out { }
  }
}

-- The place of the client's ask id, any u32 the client chose; -1 when
-- there is none. An ask asked again after its Go is no longer the id's.
fn place id u32 -> int = {
  for i in 0..ASKS {
    if outs[i].used && outs[i].client == id && !(outs[i].ready && outs[i].refused) then return i
  }
  -1
}

-- A place no ask holds; -1 when there is none.
fn freeplace -> int = {
  for i in 0..ASKS { if !outs[i].used then return i }
  -1
}

-- A Done of this cell's own, to the client.
fn answer l ref Links, id u32, status std.llm.Status, why str = {
  if let end = l.client then {
    let out = clone end
    l.client = Some end
    let _ = send out (done id std.llm.Outcome { status = status } why)
  }
}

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

-- The engine: the model's blob opened, its tokenizer and the model loaded,
-- then each ask the loop hands it, in turn. A conversation is made tokens
-- by a coroutine of its own (render), outside the GPU's block, in which
-- the tokenizer's growing tables could not shrink.
fn serve gputx wchan std.wgpu.Note, gpurx rchan std.wgpu.Note, asktx wchan ModelAsk, askrx rchan std.fs.Session, jobs rchan Job -> int = {
  let why = prepare asktx askrx
  if why.len != 0 then quit why
  let tx, asks = channel int 1
  let counts, rx = channel int 1
  let renderer = spawn coro render asks counts
  var p = Pipe { tx, rx }
  std.wgpu.runon gputx gpurx { g =>
    let t0 = monotime ()
    if engine.loadmodel g then {
      print "sys.llm: the model loaded in " ((monotime () - t0) / 1ms) " ms: " engine.uploaded " bytes, " (engine.uploaded / (engine.uploadns / 1000 + 1)) " MB/s\n"
      for job in jobs { run g job (ref p) }
    }
  }
  drop renderer
  quit "the model did not load on the GPU, or the GPU's Channel ended"
  0
}

-- The model's blob opened and its header and tokenizer read: "", or why
-- not.
fn prepare asktx wchan ModelAsk, askrx rchan std.fs.Session -> str = {
  let named, id = std.base58.decode32 BLOB
  if !named then return "the model's Blob ID is not the base58 of 32 bytes"
  if !send asktx ModelAsk { blob = id } then return "init took no ask for the model"
  let s = if let x = recv askrx then x else return "init gave no session of the model's blob"
  let t0 = monotime ()
  let status = blob.open s
  if status != std.fs.Ok then {
    print "sys.llm: the model's blob: status " (u32 status) "\n"
    return "the model's blob cannot be read"
  }
  gguf.parse ()
  tok.load ()
  print "sys.llm: the model's blob read and its tokenizer made in " ((monotime () - t0) / 1ms) " ms\n"
  ""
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
fn mine k int, serial u32 -> bool = outs[k].used && outs[k].serial == serial && !outs[k].refused

-- A job's place freed when it still holds the job's ask: one asked again
-- after its Go, which nothing else frees, or one whose client took no
-- record. A place a new ask took meanwhile is its own.
fn release k int, serial u32 = {
  if outs[k].used && outs[k].serial == serial then outs[k] = Out { }
}

-- The ends of render's: a place to make tokens of, and their count.
type Pipe = rec asks wchan int, counts rchan int

-- Each ask's conversation whose place comes made tokens: their count, -1
-- for a role that is none of std.llm's (sys.llm.chat).
fn render asks rchan int, counts wchan int -> int = {
  for k in asks { if !send counts (tokens k) then return 0 }
  0
}

-- The ids of the conversation being made.
global prompt buffer i32

-- The conversation at place k in the history (sys.llm.engine.settoken),
-- up to the context: its tokens, -1 for a role that is none.
fn tokens k int -> int = {
  trim prompt
  chat.start (ref prompt)
  for m in 0..outs[k].messages {
    let msg = messages[k * MESSAGES_MAX + m]
    let base = k * CONVERSATION_MAX + msg.start
    if let role = decode std.llm.Role (encode msg.role) then chat.message role texts[base..base + msg.len] (ref prompt) else return -1
  }
  chat.prompt (ref prompt)
  let n = prompt.len
  for i in 0..(if n < ops.MAX_CTX then n else ops.MAX_CTX) { engine.settoken i (u32 prompt[i]) }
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
  if !send p.asks k then return finish (ref j) llm.Failed "the tokenizer is gone" 0 0 0 0
  let n = if let x = recv p.counts then x else -1
  if n < 0 then return finish (ref j) llm.Failed "a role is system, user or assistant" 0 0 0 0
  if n >= ops.MAX_CTX then return finish (ref j) llm.Failed "the conversation has more tokens than the context's 8192" n 0 0 0
  let t0 = monotime ()
  let deadline = t0 + DEADLINE
  engine.reset g
  var i = 0
  var x = u32 0
  while i < n {
    let c = if n - i < ops.TC then n - i else ops.TC
    x = engine.prefill g i c
    i = i + c
    if !mine j.place j.serial then return release j.place j.serial
    if monotime () > deadline then return finish (ref j) llm.Failed "the ask took past 15 minutes" n 0 ((monotime () - t0) / 1us) 0
  }
  let t1 = monotime ()
  let most = if int outs[k].maxtokens < ops.MAX_CTX - n then int outs[k].maxtokens else ops.MAX_CTX - n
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
    if monotime () > deadline then return finish (ref j) llm.Failed "the ask took past 15 minutes" n made ((t1 - t0) / 1us) ((monotime () - t1) / 1us)
  }
  let _ = engine.quiet g
  finish (ref j) (if tok.eog (i32 x) then llm.Stop else llm.Length) "" n made ((t1 - t0) / 1us) ((monotime () - t1) / 1us)
}

-- A token's text to the client as a Piece, unless it has none: whether the
-- client took it.
fn piece j ref Job, id u32, x u32 -> bool = {
  let text = tok.piece (i32 x)
  if text.len == 0 then return true
  var r = buffer 512 byte
  let head = encode std.llm.Header { magic = std.llm.MAGIC, kind = u32 std.llm.Piece, id = id, size = u32 text.len }
  for b in head { push r b }
  for b in text { if r.len < 512 then push r b }
  if send j.out (copy r[0..r.len]) then return true
  release j.place j.serial
  false
}

-- The Done of a job's ask, and its place freed.
fn finish j ref Job, status std.llm.Status, why str, prompttokens int, tokens int, promptus int, answerus int = {
  if !mine j.place j.serial then return release j.place j.serial
  let fields = std.llm.Outcome { status = status, prompttokens = u32 prompttokens, tokens = u32 tokens, promptus = u64 promptus, answerus = u64 answerus }
  let _ = send j.out (done outs[j.place].client fields why)
  outs[j.place] = Out { }
}

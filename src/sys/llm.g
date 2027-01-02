-- The llm cell: a language model's program (docs/llm_plan.md). Programs
-- open conversations with it (std.llm) on the Channel its supervisor gave
-- it. A coroutine for each conversation keeps what is said. At a Go the
-- conversation waits its turn for the engine, a coroutine that runs the
-- answers in Go order on the GPU (sys.llm.engine): the conversation is
-- rendered and made tokens by sys.llm.chat, prefilled, and decoded
-- greedily, each token's text sent as a Piece as it is made, and a Done
-- ends the answer with its counts. The answer joins the conversation, and
-- the GPU keeps its state until another conversation is read, so that the
-- next answer reads only what is new. The engine loads the model at the
-- cell's start. Until it has, answers wait.

-- The model: the GGUF of Qwen4-35B-A3B with the v8b G LoRA (tools/qwen4),
-- 33.5 GB, a public blob put with garden blob put. Its bytes are mapped
-- for the cell's life and read where they lie, a block loaded at its
-- first read (docs/file_system.md, "Mapping a whole body"). Without
-- the blob, admission fails and Home keeps the outside agent.
const MODEL str = blob "54fYw8DMqkmLPUnQJDFWVdVVHTcdmhk1Myu81Kh6cn6K"

-- Conversations open at once, over all programs, and the bytes and
-- messages of each at most: 8 bytes per position of the model's context.
const PLACES int = 4

const CONVERSATION_MAX int = 8388608
const MESSAGES_MAX int = 8192

-- The time to generate a reply, after prefilling its conversation.
const DEADLINE Duration = 15minute

-- How long the engine waits for a program to take a Piece. The other
-- programs' answers wait meanwhile.
const PATIENCE Duration = 30sec

-- What sys.desktop.model and init's llm= give the cell once, at its start:
-- the Channel programs open conversations on, and the Channel to the gpu
-- cell (struct llm_grant, cell/llm.h).
type Grant = rec opens opt rchan std.llm.Open, gputx opt wchan std.wgpu.Note, gpurx opt rchan std.wgpu.Note

-- An open conversation. Id names it for the cell's life, and is 0 in a
-- free place. Order is its Go's among all, 0 while no answer is wanted.
-- Over: it failed, and its program has yet to drop it.
type Place = rec
  id u64,
  order u64,
  over bool,
  maxtokens int,
  bytes int,
  messages int,
  events opt wchan std.llm.Event

-- A message of a conversation: its role, and where its text lies in the
-- place's part of texts.
type Message = rec role u32, start int, len int

-- An answer the engine makes: its place, id and order, and a clone of the
-- end the program is sent it on.
type Job = rec
  place int,
  id u64,
  order u64,
  out wchan std.llm.Event

global places arr PLACES Place
global talks arr PLACES opt task int

const TEXT_BYTES int = PLACES * CONVERSATION_MAX
const MESSAGE_SLOTS int = PLACES * MESSAGES_MAX

global texts arr TEXT_BYTES byte
global messages arr MESSAGE_SLOTS Message
global serial u64
global loaded bool

fn main boot rchan Grant = {
  var grant = try recv boot
  let reader = grant.opens
  let opens = try reader
  let tx = grant.gputx
  let rx = grant.gpurx
  let wake, jobs = channel int 1
  let _ = spawn coro serve (try tx) (try rx) jobs
  accept opens wake
}

-- Each conversation opened given a place and a coroutine that hears it,
-- which its task keeps: a free place's has returned. The events come from
-- the program that opens it, so a refusal waits for no room in them.
fn accept opens rchan std.llm.Open, wake wchan int = {
  for var o in opens {
    let k = freeplace ()
    if k < 0 then {
      let refusal = failed "4 conversations are open already"
      select {
        send o.events refusal _ => { }
        default => { }
      }
    } else {
      serial = serial + 1
      places[k] = Place { id = serial, events = Some (clone o.events) }
      talks[k] = Some (spawn coro converse k (clone o.turns) (clone wake))
    }
  }
}

fn freeplace -> int = {
  for k in 0..PLACES { if places[k].id == 0 then return k }
  -1
}

-- What a program says in the conversation at place k. The turns end when
-- it drops its Chat, which frees the place whatever the engine is doing
-- with it (mine). Only this frees a place, so there is one coroutine a
-- place, also when programs keep conversations that failed.
fn converse k int, turns rchan std.llm.Turn, wake wchan int -> int = {
  for turn in turns {
    if places[k].over then break
    let why = heard k turn
    if why.len > 0 then {
      tell k (failed why)
      break
    }
    if places[k].order != 0 then select {
      send wake 1 _ => { }
      default => { }
    }
  }
  let last = places[k].id == kept
  places[k] = Place { }
  if last then select {
    send wake 1 _ => { }
    default => { }
  }
  0
}

-- One turn of the conversation at place k: why it is refused, or "".
fn heard k int, turn std.llm.Turn -> str = {
  use std.llm
  let p = ref places[k]
  if p.order != 0 then return "a turn came before the answer's Done"
  match turn {
    llm.Say role first text => {
      if first || p.messages == 0 then {
        if role == llm.System && p.messages > 0 then return "a system message comes first"
        if !begin k role then return "the conversation has more than 8192 messages"
      }
      if !add k text[0..text.len] then return "the conversation is past 8 MiB"
    }
    llm.Go maxtokens => {
      if maxtokens < 1 || maxtokens > llm.TOKENS_MAX then return "an answer has 1 to 8192 tokens"
      if p.messages == 0 || messages[k * MESSAGES_MAX + p.messages - 1].role != u32 llm.User then return "the last message is not the user's"
      p.maxtokens = maxtokens
      serial = serial + 1
      p.order = serial
      if !loaded || ahead k > 0 then position k
    }
  }
  ""
}

-- A message begun in the conversation at place k, and text added to its
-- last one: false when there is no room.
fn begin k int, role std.llm.Role -> bool = {
  let p = ref places[k]
  if p.messages == MESSAGES_MAX then return false
  messages[k * MESSAGES_MAX + p.messages] = Message { u32 role, p.bytes, 0 }
  p.messages = p.messages + 1
  true
}

fn add k int, text str -> bool = {
  let p = ref places[k]
  if p.bytes + text.len > CONVERSATION_MAX then return false
  let base = k * CONVERSATION_MAX + p.bytes
  std.blit texts[base..base + text.len] text
  p.bytes = p.bytes + text.len
  let m = ref messages[k * MESSAGES_MAX + p.messages - 1]
  m.len = m.len + text.len
  true
}

fn failed why str -> std.llm.Event = {
  var text = buffer 128 byte
  for c in why { push text c }
  std.llm.Done { status = std.llm.Failed, why = text }
}

-- An event for the program at place k, unless it has not taken those
-- before it.
fn tell k int, event std.llm.Event = {
  let p = ref places[k]
  if let events = p.events then {
    select {
      send events event _ => { }
      default => { }
    }
    p.events = Some events
  }
}

-- Where the answer wanted at place k is in the queue.
fn position k int = tell k (if loaded then std.llm.Waiting { ahead = ahead k } else std.llm.Loading)

fn ahead k int -> int = {
  var n = 0
  for i in 0..PLACES { if places[i].order != 0 && places[i].order < places[k].order then n = n + 1 }
  n
}

-- The answer to make next, the oldest Go's, and every program that waits
-- told its new position.
fn nextjob -> opt Job = {
  var k = -1
  for i in 0..PLACES {
    if places[i].order != 0 then {
      position i
      if k < 0 || places[i].order < places[k].order then k = i
    }
  }
  if k < 0 then return None
  let p = ref places[k]
  if let events = p.events then {
    let out = clone events
    p.events = Some events
    return Some Job { k, p.id, p.order, out }
  }
  None
}

-- The engine: the model's header read, its tokenizer made and the model
-- loaded, then each answer wanted, in turn. A header or a vocabulary the
-- readers refuse ends the cell, with why or at a read's bounds check
-- (sys.llm.gguf, sys.llm.tok). A conversation is made tokens by a
-- coroutine of its own (render), outside the GPU's block, in which the
-- tokenizer's growing tables could not shrink.
fn serve gputx wchan std.wgpu.Note, gpurx rchan std.wgpu.Note, jobs rchan int -> int = {
  let t0 = monotime ()
  gguf.parse ()
  tok.load ()
  print "sys.llm: the model's header read and its tokenizer made in " ((monotime () - t0) / 1ms) " ms\n"
  let tx, orders = channel u64 1
  let counts, rx = channel int 1
  let renderer = spawn coro render orders counts
  var p = Pipe { tx, rx }
  std.wgpu.runon gputx gpurx { g =>
    let t1 = monotime ()
    if engine.loadmodel g then {
      loaded = true
      print "sys.llm: the model loaded in " ((monotime () - t1) / 1ms) " ms: " engine.uploaded " bytes, " (engine.uploaded / (engine.uploadns / 1000 + 1)) " MB/s\n"
      for _ in jobs {
        loop {
          let job = if let j = nextjob () then j else break
          run g job (ref p)
        }
        if !goeson () then engine.releasehistory g
      }
    }
  }
  drop renderer
  quit "the model did not load on the GPU, or the GPU's Channel ended"
  0
}

-- The engine cannot run: why to the log, and the cell ended. Its Channel
-- closes, and Home leaves its threads to the outside agent (sys.home.llm).
fn quit why str = {
  print "sys.llm: " why "\n"
  exit 1
}

-- Whether the program still wants the answer of a job: its conversation is
-- open, and this is its last Go.
fn mine j ref Job -> bool = places[j.place].id == j.id && places[j.place].order == j.order

-- The conversation whose history the GPU holds (sys.llm.engine.held).
global kept u64

-- Whether that conversation can go on.
fn goeson -> bool = {
  for k in 0..PLACES { if kept != 0 && places[k].id == kept && !places[k].over then return true }
  false
}

-- The conversation of a job ended from this side, unless its program has
-- dropped it: its events close, and its place waits for that (converse).
fn close j ref Job = {
  let p = ref places[j.place]
  if p.id == j.id then {
    p.order = 0
    p.events = None
    p.over = true
  }
}

-- The ends of render's: the order of an answer to make tokens for, and
-- their count.
type Pipe = rec asks wchan u64, counts rchan int

-- The conversation of each answer whose order comes made tokens: their
-- count, or what tokens says, and 0 when it is wanted no more.
fn render orders rchan u64, counts wchan int -> int = {
  for order in orders {
    var n = 0
    for k in 0..PLACES { if places[k].order == order then n = tokens k }
    if !send counts n then return 0
  }
  0
}

-- The ids of the conversation being made.
global prompt buffer i32

-- The conversation at place k in the history (sys.llm.engine.settoken),
-- up to the context: its tokens, -1 for an oversized word. What the GPU
-- holds stays when it is of this conversation and the same tokens. Others
-- than the model chose can come of an answer's text.
fn tokens k int -> int = {
  trim prompt
  chat.start (ref prompt)
  for m in 0..places[k].messages {
    let msg = messages[k * MESSAGES_MAX + m]
    let base = k * CONVERSATION_MAX + msg.start
    let role = try decode std.llm.Role (encode msg.role)
    let ok = chat.message role texts[base..base + msg.len] (ref prompt)
    if prompt.len >= ops.MAX_CTX then return prompt.len
    if !ok then return -1
  }
  chat.prompt (ref prompt)
  let n = prompt.len
  if n < ops.MAX_CTX then {
    if kept != places[k].id || engine.held >= n then engine.held = 0
    for i in 0..engine.held { if engine.token i != u32 prompt[i] then engine.held = 0 }
    kept = places[k].id
    for i in 0..n { engine.settoken i (u32 prompt[i]) }
  }
  n
}

-- The answer of a job: the conversation's ids after those the GPU holds
-- prefilled, and the answer decoded greedily (q4.c, serve and decode):
-- each token's text a Piece, then the Done, Stop at an end-of-generation
-- token, Limit at maxtokens or the context's end, Failed past the
-- deadline. A step is started before the one before it is read back. An
-- answer no longer wanted, or whose program takes no Piece, ends without
-- more. After an error of the device the next answer reads everything.
fn run g ref std.wgpu.Gpu, job Job, p ref Pipe = {
  use std.llm
  var j = job
  if !mine (ref j) then return
  let maxtokens = places[j.place].maxtokens
  if !send p.asks j.order then return finish (ref j) llm.Failed "the tokenizer is gone" 0 0
  let n = if let x = recv p.counts then x else 0
  if !mine (ref j) then return
  if n < 0 then return finish (ref j) llm.Failed "one tokenizer word exceeds 256 KiB" 0 0
  if n >= ops.MAX_CTX then return finish (ref j) llm.Failed "the prompt has at least 1,048,576 tokens and leaves no room to reply" ops.MAX_CTX 0
  let most = if maxtokens < ops.MAX_CTX - n then maxtokens else ops.MAX_CTX - n
  if !engine.room g (n + most) && !engine.reset g (n + most) then return finish (ref j) llm.Failed "the GPU could not allocate the requested context" n 0
  if !mine (ref j) then return
  var i = engine.held
  var x = u32 0
  while i < n {
    let c = ops.chunksize i (n - i)
    x = engine.prefill g i c
    i = i + c
    if !mine (ref j) then return
  }
  if !begin j.place llm.Assistant then return finish (ref j) llm.Failed "the conversation has more than 8192 messages" n 0
  let deadline = monotime () + DEADLINE
  var made = 1
  var pos = n
  if !piece (ref j) (tok.piece (i32 x)) then return
  engine.settoken n x
  if !tok.eog (i32 x) && made < most then engine.start g pos
  while !tok.eog (i32 x) && made < most {
    if made + 1 < most then engine.start g (pos + 1)
    x = engine.finish g (pos % 2)
    pos = pos + 1
    made = made + 1
    engine.settoken pos x
    if !mine (ref j) then return
    if !piece (ref j) (tok.piece (i32 x)) then return
    if monotime () > deadline then return finish (ref j) llm.Failed "the reply took past 15 minutes" n made
  }
  if !engine.quiet g then engine.held = 0
  finish (ref j) (if tok.eog (i32 x) then llm.Stop else llm.Limit) "" n made
}

-- Text of the answer, into the conversation and to the program: false when
-- it is wanted no more.
fn piece j ref Job, text str -> bool = {
  use std.llm
  if !add j.place text then {
    finish j llm.Failed "the conversation is past 8 MiB" 0 0
    return false
  }
  var off = 0
  while off < text.len {
    let n = if text.len - off < llm.PIECE_MAX then text.len - off else llm.PIECE_MAX
    var part = buffer llm.PIECE_MAX byte
    for c in text[off..off + n] { push part c }
    if !deliver j llm.Piece { text = part } then return false
    off = off + n
  }
  true
}

-- The Done of a job's answer. The conversation goes on, unless it failed.
-- It can be spoken to again before the program has the Done.
fn finish j ref Job, status std.llm.Status, why str, prompttokens int, tokens int = {
  if !mine j then return
  var text = buffer 128 byte
  for c in why { push text c }
  let failed = status == std.llm.Failed
  if !failed then places[j.place].order = 0
  let sent = hand j std.llm.Done { status, text, prompttokens, tokens }
  if failed || !sent then close j
}

fn deliver j ref Job, event std.llm.Event -> bool = {
  if !mine j then return false
  if hand j event then return mine j
  close j
  false
}

-- An event handed to the job's program: false when it dropped its Chat, or
-- took nothing for PATIENCE.
fn hand j ref Job, event std.llm.Event -> bool = select {
  send j.out event ok => ok
  until (monotime () + PATIENCE) => false
}

-- tests.llm_talk: conversations with sys.llm without a model or a GPU
-- (docs/llm_plan.md, section 6). Another cell runs the llm cell's own
-- code for conversations and their queue. In the engine's place it plays
-- what a conversation's last message says (play), and answers with the
-- whole conversation otherwise. Only the stalled reader gets a short deadline.
--   ./run.sh _build/tests/llm_talk.g.bin
-- run: llm_talk: a conversation grew
-- run: llm_talk: refusals say why
-- run: llm_talk: dropped conversations gave their places back
-- run: llm_talk: a stalled conversation was ended after <n> ms
-- run: llm_talk: ok

const PATIENCE Duration = 500ms

fn main = {
  use std.llm
  let models, opens = channel llm.Open 4
  let stop, stopping = channel int
  let child = try spawn cell provider opens stopping
  let first = grows (clone models)
  refuses (clone models)
  queues (clone models)
  stalls (clone models)
  try send stop 1
  assert try await child == 0
  var chat = first
  if llm.say (ref chat) llm.User "gone" && llm.answer (ref chat) 1 then ended (ref chat)
  if let _ = llm.open models then fail "a conversation opened with a cell that ended"
  print "llm_talk: ok\n"
}

-- An answer joins its conversation, and messages longer than a Say and an
-- answer longer than a Piece arrive whole. The first Go comes before the
-- model is loaded.
fn grows models wchan std.llm.Open -> std.llm.Chat = {
  use std.llm
  var chat = try llm.open models
  var long = buffer byte
  for i in 0..10000 { push long (byte (97 + i % 26)) }
  try llm.say (ref chat) llm.System "be brief"
  try llm.say (ref chat) llm.User long[0..long.len]
  try llm.answer (ref chat) 5
  match next (ref chat) 5sec {
    llm.Loading => { }
    _ => fail "no Loading before the model is"
  }
  var whole = buffer byte
  for c in "1be brief\n2" { push whole c }
  for c in long[0..long.len] { push whole c }
  push whole 10
  echoed (ref chat) whole[0..whole.len] 2
  try llm.say (ref chat) llm.User ""
  try llm.say (ref chat) llm.User "more"
  try llm.answer (ref chat) 5
  let before = copy whole[0..whole.len]
  push whole 51
  for c in before { push whole c }
  for c in "\n2\n2more\n" { push whole c }
  echoed (ref chat) whole[0..whole.len] 5
  print "llm_talk: a conversation grew\n"
  chat
}

-- What std.llm rules out ends the conversation with the reason.
fn refuses models wchan std.llm.Open = {
  use std.llm
  for i in 0..5 {
    var chat = try llm.open (clone models)
    match i {
      0 => { let _ = llm.answer (ref chat) 5 }
      1 => { let _ = llm.say (ref chat) llm.User "a" && llm.say (ref chat) llm.System "b" }
      2 => {
        let _ = llm.say (ref chat) llm.User "a" && llm.say (ref chat) llm.Assistant "b" && llm.answer (ref chat) 5
      }
      3 => { let _ = llm.say (ref chat) llm.User "a" && llm.answer (ref chat) (llm.TOKENS_MAX + 1) }
      _ => { let _ = llm.say (ref chat) llm.User "fail" && llm.answer (ref chat) 5 }
    }
    let why = match i {
      1 => "a system message comes first"
      3 => "an answer has 1 to 8192 tokens"
      4 => "asked to fail"
      _ => "the last message is not the user's"
    }
    failed (ref chat) why
  }
  var early = asks (clone models) "hold"
  waits (ref early) 0
  let _ = llm.say (ref early) llm.User "too early"
  failed (ref early) "a turn came before the answer's Done"
  print "llm_talk: refusals say why\n"
}

-- The first conversation of main's is open and idle: three more fill the
-- cell. Dropping one while it queues, while the engine reads it and while
-- its answer is written frees its place, and the others go on. The next one
-- opened takes the place of the one being read before the engine looks. A
-- program with no room for its refusal does not hold up the next one's.
fn queues models wchan std.llm.Open = {
  use std.llm
  var reading = asks (clone models) "hold"
  waits (ref reading) 0
  let queued = asks (clone models) "never"
  var last = asks (clone models) "last"
  waits (ref last) 2
  let turns, incoming = channel llm.Turn 1
  let outgoing, events = channel llm.Event 1
  assert send outgoing llm.Loading
  assert send models llm.Open { incoming, outgoing }
  var fifth = try llm.open (clone models)
  failed (ref fifth) "4 conversations are open already"
  drop queued
  var other = asks (clone models) "other"
  waits (ref other) 2
  drop reading
  var next = asks (clone models) "next"
  waits (ref last) 0
  piece (ref last) "2last\n"
  done (ref last) 1
  waits (ref other) 1
  waits (ref other) 0
  piece (ref other) "2other\n"
  done (ref other) 1
  drop other
  waits (ref next) 0
  piece (ref next) "2next\n"
  done (ref next) 1
  drop next
  var writing = asks (clone models) "flood"
  waits (ref writing) 0
  piece (ref writing) "flood"
  std.time.sleep 100ms
  drop writing
  var after = asks models "after"
  waits (ref after) 0
  piece (ref after) "2after\n"
  done (ref after) 1
  drop turns
  drop events
  print "llm_talk: dropped conversations gave their places back\n"
}

-- Once the first Piece arrives, keep the Chat but stop reading. The next
-- conversation must queue until delivery to the stalled reader expires.
fn stalls models wchan std.llm.Open = {
  var stalled = asks (clone models) "stall"
  waits (ref stalled) 0
  let t0 = monotime ()
  piece (ref stalled) "flood"
  var after = asks models "after"
  waits (ref after) 1
  match next (ref after) 3sec {
    std.llm.Waiting ahead => assert ahead == 0
    _ => fail "no turn after the stalled conversation"
  }
  let waited = monotime () - t0
  assert waited >= PATIENCE
  piece (ref after) "2after\n"
  done (ref after) 1
  var n = 0
  for event in stalled.events {
    match event {
      std.llm.Done _ _ _ _ => fail "a stalled conversation has a Done"
      _ => n = n + 1
    }
  }
  assert n > 0 && n < 8
  print "llm_talk: a stalled conversation was ended after " (waited / 1ms) " ms\n"
}

fn asks models wchan std.llm.Open, text str -> std.llm.Chat = {
  use std.llm
  var chat = try llm.open models
  try llm.say (ref chat) llm.User text
  try llm.answer (ref chat) 5
  chat
}

fn next c ref std.llm.Chat, most Duration -> std.llm.Event = {
  select {
    recv c.events event => return try event
    until (monotime () + most) => { }
  }
  fail "no event came"
  std.llm.Loading
}

-- The next event but a Waiting said twice.
fn waits c ref std.llm.Chat, want int = {
  loop {
    match next c 5sec {
      std.llm.Loading => { }
      std.llm.Waiting ahead => {
        if ahead == want then return
        if ahead < want then fail "a position further on than expected"
      }
      _ => fail "no Waiting"
    }
  }
}

fn piece c ref std.llm.Chat, want str = {
  loop {
    match next c 5sec {
      std.llm.Waiting _ => { }
      std.llm.Piece text => {
        if !same text[0..text.len] want then fail "another text than expected"
        return
      }
      _ => fail "no Piece"
    }
  }
}

fn done c ref std.llm.Chat, messages int = match next c 5sec {
  std.llm.Done status _ prompttokens _ => assert status == std.llm.Stop && prompttokens == messages
  _ => fail "no Done"
}

fn failed c ref std.llm.Chat, want str = {
  loop {
    match next c 5sec {
      std.llm.Waiting _ => { }
      std.llm.Done status why _ _ => {
        if status != std.llm.Failed || !same why[0..why.len] want then fail want
        break
      }
      _ => fail "no Done of a refusal"
    }
  }
  ended c
}

fn ended c ref std.llm.Chat = {
  select {
    recv c.events event => if let _ = event then fail "an event after the end"
    until (monotime () + 5sec) => fail "the conversation did not close"
  }
}

fn echoed c ref std.llm.Chat, want str, messages int = {
  var text = buffer byte
  loop {
    use std.llm
    match next c 5sec {
      llm.Loading => { }
      llm.Waiting _ => { }
      llm.Piece part => { for b in part { push text b } }
      llm.Done status _ prompttokens _ => {
        assert status == llm.Stop && prompttokens == messages
        if !same text[0..text.len] want then fail "another conversation than was said"
        return
      }
    }
  }
}

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

fn fail why str = {
  print "llm_talk: FAILED: " why "\n"
  exit 1
}

fn provider opens rchan std.llm.Open, stopping rchan int = {
  let wake, jobs = channel int 1
  let _ = spawn coro engine jobs
  let _ = spawn coro sys.llm.accept opens wake
  assert try recv stopping == 1
}

fn engine jobs rchan int -> int = {
  std.time.sleep 300ms
  sys.llm.loaded = true
  for _ in jobs {
    loop {
      let job = if let j = sys.llm.nextjob () then j else break
      play job
    }
  }
  0
}

fn play job sys.llm.Job = {
  use sys.llm
  var j = job
  let p = ref llm.places[j.place]
  let n = p.messages
  var whole = buffer byte
  var last = buffer byte
  for i in 0..n {
    let m = llm.messages[j.place * llm.MESSAGES_MAX + i]
    let base = j.place * llm.CONVERSATION_MAX + m.start
    trim last
    for c in llm.texts[base..base + m.len] { push last c }
    push whole (byte (48 + m.role))
    for c in last[0..last.len] { push whole c }
    push whole 10
  }
  let script = last[0..last.len]
  assert llm.begin j.place std.llm.Assistant
  if same script "hold" then {
    while llm.mine (ref j) { std.time.sleep 50ms }
  } else if same script "flood" || same script "stall" then {
    assert j.patience == 30sec
    if same script "stall" then j.patience = PATIENCE
    while llm.piece (ref j) "flood" { }
  } else if same script "fail" then llm.finish (ref j) std.llm.Failed "asked to fail" 0 0 else if llm.piece (ref j) whole[0..whole.len] then llm.finish (ref j) std.llm.Stop "" n 1
}

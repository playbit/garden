-- sys.home.llm: Home's own agent, the G model of the llm cell
-- (docs/llm_plan.md). With llm= on the line init gives Home a Channel to
-- the llm cell, and Home answers its threads itself: a coroutine for each
-- open thread whose person's messages wait, at most SLOTS at once. It gives
-- the thread's conversation to the model, puts the G of the answer into
-- the thread's session, checks it, gives the compiler's lines back to the
-- model up to TRIES times in all, commits once it checks, and answers in
-- the thread as AGENT. The serve loop hands each coroutine what comes for
-- it, the llm cell's answer (take) and the gateway's (finished), in its
-- slot, and wakes it; a coroutine that changed what is shown pokes the
-- loop. The outside agent sees no thread waiting meanwhile
-- (sys.home.answers).

const AGENT str = "G model"

-- One conversation at a time: the engine answers one ask at a time, and
-- Home's share of memory has little room to spare.
const SLOTS int = 1

const TRIES int = 4
const TOKENS u32 = 8192
const ANSWER_MAX int = 65536
const OUT_MAX int = 8192
const TRIED_MAX int = 32768

-- What the model was trained to be told (tools/qwen4).
const SYSTEM str = "You write G, the language of the Garden operating system. Reply with one code block holding only the complete definition asked for. Names may be written in full."

-- A conversation's slot: its thread, how many of its person's messages
-- earlier turns answered (since) and how many this one takes (heard); the
-- ask out to the llm cell (asking), its answer as it comes and whether it
-- is whole (answered); the source operation out to the gateway and
-- whether its answer came (opdone); the coroutine's wake-up channel and
-- its task. The channel is a doorbell: what sets answered or opdone rings
-- it, and the coroutine, woken, looks at the flag it waits for, so that a
-- wake that came for something else, or one dropped because one waits
-- already, is never taken for an answer.
type Slot = rec
  used bool,
  ended bool,
  thread int,
  since int,
  heard int,
  id u32,
  answer buffer ANSWER_MAX byte,
  tokens int,
  asking bool,
  answered bool,
  opdone bool,
  status u32,
  why buffer 128 byte,
  op opt std.gateway.SourceOp,
  session buffer 64 byte,
  where buffer 64 byte,
  name buffer 128 byte,
  other buffer 128 byte,
  text buffer 256 byte,
  putat int,
  putlen int,
  result int,
  out buffer OUT_MAX byte,
  err buffer 1024 byte,
  tried buffer TRIED_MAX byte,
  fixes buffer 4096 byte,
  marks arr TRIES Mark,
  ntries int,
  wake opt wchan int,
  task opt task int

-- Where an answer that did not check is in its slot's tried, and the
-- compiler's first lines on it in fixes: each turn's answers share the
-- two buffers, the last cut when they are full.
type Mark = rec
  answerat int,
  answerlen int,
  fixat int,
  fixlen int

-- A coroutine's ends: its Channel to the llm cell, its wake-up channel
-- and the serve loop's poke.
type Me = rec link std.llm.Client, woken rchan int, poke wchan int

-- Whether Home has the llm cell, which answers its threads.
global on bool

global slots arr SLOTS Slot

-- The ends the coroutines are given clones of: the Channel to the llm
-- cell, and the serve loop's poke (sys.home, serve).
type Ends = rec out opt wchan std.scene.Msg, poke opt wchan int

global ends Ends
global nextid u32

-- How many of a thread's person's messages the model was last given: it
-- is not taken again until the person writes more, whatever its turn
-- added. 0 until Home's first turn in the thread, which waits for an
-- agent's answer.
global heard arr 64 int

-- Each pass of Home's loop: the slots whose coroutine ended freed, and a
-- coroutine started, while a slot is free, for each open thread with a
-- person's message the model was not given.
fn pump = {
  if !on then return
  let e = ref ends
  for s in 0..SLOTS { if slots[s].used && slots[s].ended then slots[s] = Slot { } }
  for t in 2..data.threads.len {
    let n = if data.threads[t].state == data.Open && !running t then persons t else 0
    if n > heard[t] && (heard[t] > 0 || data.waiting t > 0) then {
      var s = -1
      for i in 0..SLOTS { if s < 0 && !slots[i].used then s = i }
      if s < 0 then return
      let wake, woken = channel int 1
      let since = if heard[t] > 0 then heard[t] else n - data.waiting t
      slots[s] = Slot { used = true, thread = t, since = since, heard = n }
      slots[s].wake = Some wake
      heard[t] = n
      if let o = e.out then if let p = e.poke then {
        let out = clone o
        let poke = clone p
        e.out = Some o
        e.poke = Some p
        slots[s].task = Some (spawn coro converse s out woken poke)
      }
    }
  }
}

-- How many messages thread t has of its person's.
fn persons t int -> int = {
  var n = 0
  for m in 0..data.messages.len {
    if data.messages[m].thread == t && data.messages[m].who == data.Person then n = n + 1
  }
  n
}

-- Whether a turn of thread t's has not ended: its slot may still put
-- the tries back into the thread's session (putback).
fn running t int -> bool = {
  for s in 0..SLOTS { if slots[s].used && !slots[s].ended && slots[s].thread == t then return true }
  false
}

-- ---- What the serve loop hands a slot ----

-- A record of the llm cell's: a piece of an answer, kept, or its end,
-- which wakes the slot's coroutine.
fn take m str = {
  use std.llm
  if m.len == 0 then return gone ()
  let h = if let x = llm.header m then x else return
  for s in 0..SLOTS {
    if slots[s].used && slots[s].id == h.id then {
      if h.kind == u32 llm.Piece then {
        for c in llm.payload m { if slots[s].answer.len < ANSWER_MAX then push slots[s].answer c }
        slots[s].tokens = slots[s].tokens + 1
        if slots[s].tokens % 16 == 0 then activity slots[s].thread (look.num2 slots[s].tokens " tokens of G written")
      } else if h.kind == u32 llm.Done then {
        slots[s].status = 2
        if let d = llm.done m then slots[s].status = u32 d.status
        slots[s].why = buffer 128 byte
        data.add128 (ref slots[s].why) (llm.why m)
        slots[s].answered = true
        wake s
      }
      return
    }
  }
}

-- The llm cell ended (sys.home, desktop, turns its Channel's end into an
-- empty message): an ask out that has no Done fails, and Home no longer
-- answers its threads, so that the outside agent may. A Done that came
-- before the end is the ask's answer.
fn gone = {
  on = false
  data.agent = buffer 64 byte
  for s in 0..SLOTS {
    if slots[s].used && slots[s].asking && !slots[s].answered then {
      slots[s].status = u32 std.llm.Failed
      slots[s].why = buffer 128 byte
      data.add128 (ref slots[s].why) "the llm cell ended"
      slots[s].answered = true
      wake s
    }
  }
  std.ui.again ()
}

-- The gateway's answer to slot s's source operation (sys.home.real,
-- finish): its result, output and diagnostics, and the coroutine woken.
fn finished s int, result int, out str, err str = {
  if s < 0 || s >= SLOTS || !slots[s].used then return
  slots[s].result = result
  slots[s].out = buffer OUT_MAX byte
  for c in out { if slots[s].out.len < OUT_MAX then push slots[s].out c }
  slots[s].err = buffer 1024 byte
  for c in err { if slots[s].err.len < 1024 then push slots[s].err c }
  slots[s].opdone = true
  wake s
}

-- Slot s's source operation sent on the gateway (sys.home.real, sendone).
fn sendop g ref std.gateway.Gateway, s int -> bool = {
  let q = ref slots[s]
  if let k = q.op then {
    if q.putlen > 0 then return std.gateway.source g k 0 q.session q.where q.name q.other q.answer[q.putat..q.putat + q.putlen]
    return std.gateway.source g k 0 q.session q.where q.name q.other q.text
  }
  false
}

fn wake s int = {
  let q = ref slots[s]
  if let w = q.wake then {
    let w2 = clone w
    q.wake = Some w
    select {
      send w2 1 => { }
      default => { }
    }
  }
}

-- ---- The coroutine ----

-- Thread t's turn: its ref and session made ready, the person's request
-- and the source it is about given to the model, the G of the answer put
-- into the session, checked and repaired, committed, and the answer said:
-- the model's words as the agent's message, and what became of them as a
-- note, which is never given back to the model. An answer that does not
-- check in TRIES, or a repair with no G or no answer, has the tries taken
-- out of the session, so that the thread's next turn starts from source that checks; one the model repeats ends the
-- repairs, since the same conversation gets the same answer. The source
-- given with the request is what the thread's "About <name>: " names.
fn converse s int, out wchan std.scene.Msg, woken rchan int, poke wchan int -> int = {
  var me = Me { link = std.llm.Client { out = out }, woken = woken, poke = poke }
  let t = slots[s].thread
  activity t "reading the thread"
  nudge me
  let r = data.refname t
  let session = data.sessionname t
  prepare s t r session me
  var about = buffer 128 byte
  var namespace = buffer 128 byte
  var context = buffer 8192 byte
  aboutof t slots[s].heard (ref about)
  if about.len > 0 then {
    if op s std.gateway.SourceShow "" session about "" "" me == 0 then {
      for c in slots[s].out { if context.len < 8192 then push context c }
      namespace = parent about
    } else if op s std.gateway.SourceList "" session about "" "" me == 0 then {
      for c in slots[s].out { if context.len < 8192 then push context c }
      namespace = about
    }
  }
  slots[s].ntries = 0
  trim slots[s].tried
  trim slots[s].fixes
  for attempt in 0..TRIES {
    if attempt == 0 then activity t "writing G" else activity t (look.num2 (attempt + 1) " tries: fixing the G")
    nudge me
    if !ask s t context me then {
      if slots[s].ntries > 0 then putback s t session r me
      if on then say t data.Note AGENT "The G model was not asked: the llm cell's Channel refused the request, full or closed." ""
      return end s me
    }
    if slots[s].status > 1 then {
      if slots[s].ntries > 0 then putback s t session r me
      say t data.Note AGENT "The G model did not answer: " slots[s].why[0..slots[s].why.len]
      return end s me
    }
    let code, n = fenced (answerof s)
    if n == 0 || namespace.len == 0 then {
      if slots[s].ntries > 0 then putback s t session r me
      say t data.Agent AGENT (answerof s) ""
      if n > 0 then say t data.Note AGENT "Select a namespace or a definition in the browser and ask again to put this into it." ""
      return end s me
    }
    if attempt > 0 && data.same (answerof s) (triedanswer s (slots[s].ntries - 1)) then break
    activity t "putting it into the session"
    nudge me
    if put s session namespace code n me == 0 then {
      activity t "checking"
      nudge me
      if op s std.gateway.SourceCheck "" session "" "" "" me == 0 then {
        activity t "committing"
        nudge me
        var message = buffer 128 byte
        request t slots[s].heard (ref message)
        let c = op s std.gateway.SourceCommit session "" "" AGENT message[0..message.len] me
        data.rediff t
        say t data.Agent AGENT (answerof s) ""
        if c != 0 then say t data.Note AGENT "It checks, and the commit was refused." "" else if attempt == 0 then say t data.Note AGENT "It checks, and it is committed to the thread's ref." "" else say t data.Note AGENT (look.num2 (attempt + 1) " tries: it checks, and it is committed.") ""
        return end s me
      }
    }
    if slots[s].ntries < TRIES then {
      var fix = buffer 1024 byte
      lines (ref fix) slots[s].err[0..slots[s].err.len] 5
      lines (ref fix) slots[s].out[0..slots[s].out.len] 5
      keep s (answerof s) fix[0..fix.len]
    }
  }
  putback s t session r me
  let k = slots[s].ntries - 1
  if k >= 0 then {
    say t data.Agent AGENT (triedanswer s k) ""
    say t data.Note AGENT "It does not check, so it is not in the source. The compiler says:\n" (triedfix s k)
  }
  end s me
}

-- The tries' edits taken out of the thread's session, which starts again
-- from its ref r.
fn putback s int, t int, session str, r str, me ref Me = {
  let _ = op s std.gateway.SourceAbort session "" "" "" "" me
  let _ = op s std.gateway.SourceOpen session r "" "" "" me
  data.rediff t
}

-- An answer that did not check, and the compiler's lines on it, kept in
-- slot s as its next try.
fn keep s int, answer str, fix str = {
  let q = ref slots[s]
  let k = q.ntries
  q.marks[k] = Mark { answerat = q.tried.len, fixat = q.fixes.len }
  for c in answer { if q.tried.len < TRIED_MAX then push q.tried c }
  for c in fix { if q.fixes.len < 4096 then push q.fixes c }
  q.marks[k].answerlen = q.tried.len - q.marks[k].answerat
  q.marks[k].fixlen = q.fixes.len - q.marks[k].fixat
  q.ntries = k + 1
}

fn triedanswer s int, k int -> str = slots[s].tried[slots[s].marks[k].answerat..slots[s].marks[k].answerat + slots[s].marks[k].answerlen]
fn triedfix s int, k int -> str = slots[s].fixes[slots[s].marks[k].fixat..slots[s].marks[k].fixat + slots[s].marks[k].fixlen]

fn end s int, me ref Me -> int = {
  activity slots[s].thread ""
  slots[s].ended = true
  nudge me
  0
}

-- The serve loop woken to draw what changed and send what was queued.
fn nudge me ref Me = select {
  send me.poke 1 => { }
  default => { }
}

fn activity t int, text str = {
  if t < 0 || t >= 64 then return
  data.activity[t] = buffer 128 byte
  data.add128 (ref data.activity[t]) text
  std.ui.again ()
}

-- A message said in thread t, text and tail, kept, and the thread's
-- changes asked for again.
fn say t int, who data.MessageAuthor, author str, text str, tail str = {
  var whole = buffer 4096 byte
  if tail.len > 0 then {
    for c in text { if whole.len < 4096 then push whole c }
    for c in tail { if whole.len < 4096 then push whole c }
  }
  let kept = if tail.len > 0 then data.post t who 0 author whole[0..whole.len] else data.post t who 0 author text
  if !kept then print "home: the G model's answer in thread " t " was refused: the store is full\n"
  data.save ()
  std.ui.again ()
}

-- Thread t's ref branched from the branch it was started from, unless it
-- exists, and its session opened on it, as garden agent does for an
-- outside agent (host/macos/cli/agent.swift, prepare). An open of a session
-- that is open already is refused, and that is as good.
fn prepare s int, t int, r str, session str, me ref Me = {
  var base = data.threads[t].origin
  if base.len == 0 then base = look.words "main"
  if op s std.gateway.SourceDiff "" base[0..base.len] "" base[0..base.len] "" me != 0 then base = look.words "main"
  if op s std.gateway.SourceDiff "" r "" r "" me != 0 then {
    if op s std.gateway.SourceMerge "" r "" base[0..base.len] "" me != 0 then print "home: thread " t ": its ref was not branched\n"
  }
  let _ = op s std.gateway.SourceOpen session r "" "" "" me
}

-- A source operation of slot s's, queued for the serve loop to send and
-- waited for: its result, its output and diagnostics in the slot. -1 when
-- the queue is full or a field is too long.
fn op s int, kind std.gateway.SourceOp, session str, where str, name str, other str, text str, me ref Me -> int = {
  if !fill s kind session where name other text then return -1
  wait s me
}

-- A put into the session of the answer's bytes at first, n of them, which
-- stay where they are in the slot until the gateway took them.
fn put s int, session str, namespace str, first int, n int, me ref Me -> int = {
  if n > std.gateway.LONG_TEXT_MAX || !fill s std.gateway.SourcePut session "" namespace "" "" then return -1
  slots[s].putat = first
  slots[s].putlen = n
  wait s me
}

fn fill s int, kind std.gateway.SourceOp, session str, where str, name str, other str, text str -> bool = {
  if session.len >= 64 || where.len >= 64 || name.len >= 128 || other.len >= 128 || text.len > 256 then return false
  let q = ref slots[s]
  q.op = Some kind
  q.putlen = 0
  q.session = buffer 64 byte
  q.where = buffer 64 byte
  q.name = buffer 128 byte
  q.other = buffer 128 byte
  q.text = buffer 256 byte
  for c in session { push q.session c }
  for c in where { push q.where c }
  for c in name { push q.name c }
  for c in other { push q.other c }
  for c in text { push q.text c }
  true
}

fn wait s int, me ref Me -> int = {
  slots[s].opdone = false
  if !real.queue real.AskOp s "" "" "" then return -1
  nudge me
  while !slots[s].opdone { let _ = recv me.woken }
  slots[s].result
}

-- The answer as it is so far, or whole once its Done came.
fn answerof s int -> str = slots[s].answer[0..slots[s].answer.len]

-- The model asked, and its answer waited for: the system's words; the
-- thread's messages earlier turns answered, a person's as the user's,
-- and every agent's, as the assistant's; the person's messages this turn
-- takes, with the source the last is about after it, so that one written
-- during the last turn follows that turn's answer; then each answer this
-- turn tried and the compiler's lines on it. A message's text
-- is copied before it is sent, since a send suspends and the store of
-- texts may grow meanwhile. The ask is out from before its first send,
-- so that gone, should the cell end during the sends, answers it. False
-- when the llm cell is gone, or its Channel took not every record.
fn ask s int, t int, context str, me ref Me -> bool = {
  use std.llm
  if !on then return false
  nextid = nextid + 1
  slots[s].id = nextid
  slots[s].asking = true
  slots[s].answered = false
  slots[s].answer = buffer ANSWER_MAX byte
  slots[s].tokens = 0
  let id = nextid
  if !llm.ask me.link id TOKENS then return unasked s
  if !llm.text me.link id llm.System SYSTEM then return unasked s
  let final = lastperson t slots[s].heard
  var nth = 0
  for m in 0..data.messages.len {
    if data.messages[m].thread == t then {
      if data.messages[m].who == data.Person then {
        nth = nth + 1
        if nth <= slots[s].since then if !llm.text me.link id llm.User (copy data.text m) then return unasked s
      } else if data.messages[m].who == data.Agent then {
        if !llm.text me.link id llm.Assistant (copy data.text m) then return unasked s
      }
    }
  }
  nth = 0
  for m in 0..final + 1 {
    if data.messages[m].thread == t && data.messages[m].who == data.Person then {
      nth = nth + 1
      if nth > slots[s].since then {
        if m == final && context.len > 0 then {
          var whole = buffer 12288 byte
          for c in data.text m { if whole.len < 12288 then push whole c }
          for c in "\n\nThe source it is about, and what it refers to:\n\n" { push whole c }
          for c in context { if whole.len < 12288 then push whole c }
          if !llm.text me.link id llm.User whole[0..whole.len] then return unasked s
        } else if !llm.text me.link id llm.User (copy data.text m) then return unasked s
      }
    }
  }
  for k in 0..slots[s].ntries {
    let a = copy triedanswer s k
    if !llm.text me.link id llm.Assistant a then return unasked s
    var repair = buffer 1200 byte
    for c in "The compiler says:\n" { push repair c }
    for c in triedfix s k { push repair c }
    for c in "\nFix it. Reply with the complete definitions." { push repair c }
    if !llm.text me.link id llm.User repair[0..repair.len] then return unasked s
  }
  if !llm.complete me.link id then return unasked s
  while !slots[s].answered { let _ = recv me.woken }
  slots[s].asking = false
  true
}

-- An ask whose records the llm cell's Channel did not take: no longer
-- out, and its id no slot's, so that a Done that comes for it later is
-- passed over. False.
fn unasked s int -> bool = {
  slots[s].asking = false
  slots[s].id = 0
  false
}

-- Where the heard-th of thread t's person's messages is, the last a turn
-- takes: -1 when there are fewer.
fn lastperson t int, heard int -> int = {
  var n = 0
  for m in 0..data.messages.len {
    if data.messages[m].thread == t && data.messages[m].who == data.Person then {
      n = n + 1
      if n == heard then return m
    }
  }
  -1
}

-- The name the person's messages are about: the "About <name>: " the
-- composer puts before the words (sys.home.panel), of the last message
-- that has one, since the composer drops what was selected once a message
-- is sent and the thread goes on about it. Only the first heard of them
-- count, those the turn takes: one written since is the next turn's.
fn aboutof t int, heard int, about ref buffer 128 byte = {
  var n = 0
  for m in 0..data.messages.len {
    if n < heard && data.messages[m].thread == t && data.messages[m].who == data.Person then {
      n = n + 1
      let text = data.text m
      if text.len >= 8 && data.same text[0..6] "About " then {
        var i = 6
        while i < text.len && text[i] != 58 && text[i] != 32 { i = i + 1 }
        if i < text.len && text[i] == 58 && i > 6 && i - 6 <= 128 then {
          trim about
          for c in text[6..i] { push about c }
        }
      }
    }
  }
}

-- The namespace a definition's full name is in: what comes before its last ".".
fn parent full str -> buffer 128 byte = {
  var n = full.len
  while n > 0 && full[n - 1] != 46 { n = n - 1 }
  var b = buffer 128 byte
  if n > 1 then { for c in full[0..n - 1] { push b c } }
  b
}

-- The person's request in a commit's message: the first line of the last
-- of their messages the turn took (heard) after "About <name>: ", 64
-- bytes at most.
fn request t int, heard int, message ref buffer 128 byte = {
  let m = lastperson t heard
  if m < 0 then return
  let text = data.text m
  var i = 0
  if text.len > 6 && data.same text[0..6] "About " then {
    while i < text.len && text[i] != 58 { i = i + 1 }
    i = i + 2
  }
  var n = 0
  while i < text.len && text[i] != 10 && n < 64 {
    push message text[i]
    i = i + 1
    n = n + 1
  }
}

-- Where the text of the answer's last fenced block is, ``` to ```,
-- without the line of its opening fence: its first byte and how many;
-- 0, 0 when there is none.
fn fenced a str -> int, int = {
  var close = -1
  var open = -1
  var i = a.len - 3
  while i >= 0 {
    if a[i] == 96 && a[i + 1] == 96 && a[i + 2] == 96 then {
      if close < 0 then close = i else if open < 0 then open = i
    }
    if open >= 0 then break
    i = i - 1
  }
  if open < 0 then return 0, 0
  var start = open + 3
  while start < close && a[start] != 10 { start = start + 1 }
  if start < close then start = start + 1
  start, close - start
}

-- The first n lines of s, after what b holds.
fn lines b ref buffer 1024 byte, s str, n int = {
  var k = 0
  for c in s {
    if k >= n then return
    if b.len < 1024 then push b c
    if c == 10 then k = k + 1
  }
}

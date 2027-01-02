-- sys.home.llm: Home's own agent, the G model of the llm cell
-- (docs/llm_plan.md). A desktop can give Home a Channel to
-- the llm cell, and Home answers its threads itself: a coroutine for each
-- open thread whose person's messages wait, at most SLOTS at once. It gives
-- the thread's conversation to the model, puts the G of the answer into
-- the thread's session, checks it, gives the compiler's lines back to the
-- model up to TRIES times in all, commits once it checks, and answers in
-- the thread as AGENT. Each coroutine holds its conversation with the
-- model (std.llm) and hears its answer whatever else it waits for (hear).
-- The serve loop puts the gateway's answers in its slot (finished) and
-- wakes it; a coroutine that changed what is shown pokes the loop. The
-- outside agent sees no thread waiting meanwhile (sys.home.answers).

const AGENT str = "G model"

-- One conversation at a time: the engine answers one ask at a time, and
-- Home's share of memory has little room to spare.
const SLOTS int = 1

const TRIES int = 4
const ANSWER_MAX int = 65536
const TRIED_MAX int = 32768

-- Home puts definitions as they arrive and checks at block boundaries.
const SYSTEM str = "You write G, the language of the Garden operating system. Start G fences at the left margin. Send short fenced G blocks as you work, with a complete definition or a group that checks together in each. Start declarations at the left margin. For an app, implement the requested behavior in a runnable fn main. Put the helpers it needs in the same or an earlier block."

-- What a request for a new app is told of windows. lang/test.sh --docs
-- checks the code in it.
const WINDOW_API str = "An app that only prints is fn main = { ... } with print. An app that a person looks at or clicks, such as a game, a clock or a tool, has a window and looks like this. `use std.ui` is the first line of each function that writes ui.\n```g\nfn main startup std.start.Grants = {\n  use std.ui\n  var grants = startup\n  var w = ui.window (ref grants)\n  var presses = 0\n  loop {\n    if ui.due () then ui.frame (ref w) {\n      ui.box { gap = 8 } {\n        var line = buffer 64 byte\n        for c in \"Presses \" { push line c }\n        number (ref line) presses\n        ui.text line 0x3c003c003c003c00\n        ui.box { row = true, gap = 8 } {\n          let p = ui.press 1 { w = 80, h = 28 } { _ => ui.text \"Press\" 0x3c003c003c003c00 }\n          if p.clicked then {\n            presses = presses + 1\n            ui.again ()\n          }\n        }\n      }\n    } else ui.handle (try recv w.inbox)\n  }\n}\n\nfn number out ref buffer 64 byte, n int = {\n  var unit = 1\n  while n / unit > 9 || n / unit < -9 { unit = unit * 10 }\n  if n < 0 then push out 45\n  while unit > 0 {\n    let d = n / unit % 10\n    push out (digit (if d < 0 then -d else d))\n    unit = unit / 10\n  }\n}\n```\nui.text draws a str and formats no numbers, so number pushes the digits. number and heading are not in the library. Write them in the app when it needs them. Each button needs an integer key of its own. After a click changes state, call ui.again (). A box is a column, or a row with row = true. Colors are u64: 0x3c003c003c003c00 is white, 0x3c00000000000000 black. For a weight from 100 to 900 and a size in 64ths of a pixel:\n```g\nfn heading words str = {\n  use std.ui\n  ui.cutat words 0x3c003c003c003c00 ui.Center (std.text.variation.coord 700) (20 * 64)\n}\n```"

-- A conversation's slot: its thread, how many of its person's messages
-- earlier turns answered (since) and how many this one takes (heard);
-- the model's answer as it comes and whether it is whole (answered);
-- the source operation out to the gateway and whether its answer came
-- (opdone); whether the turn is over and only its session is left to
-- drop (over), which a discard does not stop; the coroutine's wake-up
-- channel and its task. The channel is a doorbell: what sets opdone
-- rings it, and the coroutine, woken, looks at the flag it waits for,
-- so that a wake that came for something else, or one dropped because
-- one waits already, is never taken for an answer.
type Slot = rec
  used bool,
  over bool,
  ended bool,
  thread int,
  since int,
  heard int,
  answer buffer ANSWER_MAX byte,
  clipped bool,
  answered bool,
  opdone bool,
  status u32,
  why buffer 128 byte,
  op opt std.gateway.SourceOp,
  session buffer 64 byte,
  where buffer 64 byte,
  draft real.Draft,
  name buffer 128 byte,
  other buffer 128 byte,
  text buffer 256 byte,
  putat int,
  putlen int,
  result int,
  out buffer std.gateway.LONG_TEXT_MAX byte,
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

-- A coroutine's ends: the Channel it opens conversations on, the open
-- one, its wake-up channel and the serve loop's poke. Between an answer and
-- its repair the conversation's events are in idle, where hear does not
-- listen.
type Me = rec
  models wchan std.llm.Open,
  turns opt wchan std.llm.Turn,
  events opt rchan std.llm.Event,
  idle opt rchan std.llm.Event,
  woken rchan int,
  poke wchan int

-- Whether Home has the llm cell, which answers its threads.
global on bool

global slots arr SLOTS Slot

-- The ends the coroutines are given clones of: the Channel to the llm
-- cell, and the serve loop's poke (sys.home, serve).
type Ends = rec models opt wchan std.llm.Open, poke opt wchan int

global ends Ends

-- The Channel to the llm cell for a program that Home starts.
fn lend -> opt wchan std.llm.Open = {
  let e = ref ends
  if let models = e.models then {
    e.models = Some (clone models)
    return Some models
  }
  None
}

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
      if let o = e.models then if let p = e.poke then {
        let models = clone o
        let poke = clone p
        e.models = Some o
        e.poke = Some p
        slots[s].task = Some (spawn coro converse s models woken poke)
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

-- Whether a turn is still working on this thread.
fn running t int -> bool = {
  for s in 0..SLOTS { if slots[s].used && !slots[s].ended && slots[s].thread == t then return true }
  false
}

-- A turn may be waiting for the next piece when its thread is discarded
-- or landed. Wake it even if the model has no more output to send.
fn closed t int = {
  for s in 0..SLOTS {
    if slots[s].used && !slots[s].over && slots[s].thread == t then {
      if real.withdrawop s then {
        slots[s].opdone = true
        slots[s].result = -1
      }
      wake s
    }
  }
}

-- ---- What the serve loop hands a slot ----

-- The gateway's answer to slot s's source operation (sys.home.real,
-- finish): its result, output and diagnostics, and the coroutine woken.
fn finished s int, result int, out str, err str = {
  if s < 0 || s >= SLOTS || !slots[s].used then return
  slots[s].result = result
  trim slots[s].out
  for c in out { if slots[s].out.len < std.gateway.LONG_TEXT_MAX then push slots[s].out c }
  slots[s].err = buffer 1024 byte
  for c in err { if slots[s].err.len < 1024 then push slots[s].err c }
  slots[s].opdone = true
  wake s
}

-- Slot s's source operation sent on the gateway (sys.home.real, sendone).
fn sendop g ref std.gateway.Gateway, s int -> bool = {
  let q = ref slots[s]
  if let k = q.op then {
    use std.gateway
    if k == gateway.SourceShow || k == gateway.SourceList || k == gateway.SourcePut || k == gateway.SourceCheck || k == gateway.SourceCommit || k == gateway.SourceAbort then {
      let text = if q.putlen > 0 then q.answer[q.putat..q.putat + q.putlen] else q.text[0..q.text.len]
      return gateway.sourceat g k gateway.SOURCE_IF_SESSION q.session (data.refname q.thread) q.name q.other text 0 (sha256 (encode q.draft))
    }
    return gateway.source g k 0 q.session q.where q.name q.other q.text
  }
  false
}

fn wake s int = {
  let q = ref slots[s]
  if let w = q.wake then {
    let w2 = clone w
    q.wake = Some w
    select {
      send w2 1 _ => { }
      default => { }
    }
  }
}

-- ---- The coroutine ----

-- The next thing that comes for slot s: a wake of the serve loop's, or an
-- event of the conversation, kept in the slot. Whether it is one to look
-- at, which a piece without a line's end is not. Every wait of the
-- coroutine's is here, so that a source operation does not hold up the
-- engine, and with it the other programs' answers.
fn hear s int, me ref Me -> bool = select {
  recv me.woken _ => true
  recv me.events event => {
    let look = took s event
    if slots[s].answered then pause s me
    nudge me
    look
  }
}

-- An event of slot s's conversation. Home takes its events as they come, so
-- a conversation that closes before its Done tells that the llm cell has
-- gone.
fn took s int, event opt std.llm.Event -> bool = {
  use std.llm
  let q = ref slots[s]
  if let e = event then {
    match e {
      llm.Loading => {
        activity q.thread "Loading model"
        return false
      }
      llm.Waiting ahead => {
        activity q.thread (if ahead > 0 then "Waiting for the model" else if q.ntries > 0 then "Reading compiler diagnostics" else "Reading prompt")
        return false
      }
      llm.Piece text => {
        if q.answer.len == 0 then activity q.thread (if q.ntries > 0 then "Writing repaired code" else "Writing code")
        var newline = false
        for c in text {
          if q.answer.len < ANSWER_MAX then push q.answer c else q.clipped = true
          if c == 10 then newline = true
        }
        return newline
      }
      llm.Done status why _ _ => {
        q.status = u32 status
        q.why = why
      }
    }
  } else {
    q.status = u32 llm.Failed
    q.why = buffer 128 byte
    data.add128 (ref q.why) "the llm cell ended"
    gone ()
  }
  q.answered = true
  true
}

-- The conversation dropped, which stops an answer not done.
fn hangup me ref Me = {
  me.turns = None
  me.events = None
  me.idle = None
}

-- The conversation kept after its answer for a repair to go on in, unless
-- it failed or the slot has not all of the answer.
fn pause s int, me ref Me = {
  let events = me.events
  me.events = None
  if slots[s].status == u32 std.llm.Failed || slots[s].clipped then hangup me else me.idle = events
}

-- The llm cell has gone: Home no longer answers its threads, so that the
-- outside agent may.
fn gone = {
  ends.models = None
  on = false
  data.agent = buffer 64 byte
  std.ui.again ()
}

-- One turn, then its clean session dropped and its slot given back.
fn converse s int, models wchan std.llm.Open, woken rchan int, poke wchan int -> int = {
  var me = Me { models = models, woken = woken, poke = poke }
  turn s me
  hangup me
  slots[s].over = true
  release s me
  activity slots[s].thread ""
  slots[s].ended = true
  nudge me
  0
}

-- Complete definitions go into the open thread session while the model
-- writes. Repairs update the draft in place. A checked turn that started
-- clean advances the ref. The stored reply names the resulting source.
fn turn s int, me ref Me = {
  use std.gateway
  let t = slots[s].thread
  activity t "Reading source"
  nudge me
  let r = data.refname t
  let session = data.sessionname t
  let draft = prepare s t r session me
  if draft < 0 then {
    say t data.Agent AGENT "Could not open the thread's source session: " slots[s].err
    return
  }
  var about = buffer 128 byte
  var namespace = buffer 128 byte
  var context = copy WINDOW_API
  aboutof t slots[s].heard (ref about)
  let show = if about.len > 0 then op s gateway.SourceShow session "" about "" "" me else -1
  if show == 0 then {
    namespace = parent about
    context = copy slots[s].out[0..slots[s].out.len]
  } else if show != gateway.SOURCE_CHANGED then {
    if about.len > 0 then namespace = about else data.add128 (ref namespace) (look.num "app.thread" t)
    let listed = op s gateway.SourceList session "" namespace "" "" me
    if listed == 0 then {
      context = bodies s session namespace (copy slots[s].out[0..slots[s].out.len]) me
    } else if about.len > 0 && listed != gateway.SOURCE_CHANGED then {
      say t data.Agent AGENT "Could not read the selected source: " about
      return
    }
  }
  if slots[s].result == gateway.SOURCE_CHANGED then {
    say t data.Agent AGENT "Stopped reading source. " slots[s].err
    return
  }
  slots[s].ntries = 0
  trim slots[s].tried
  trim slots[s].fixes
  var staged = false
  for attempt in 0..TRIES {
    if attempt == 0 then activity t "Reading prompt" else activity t "Reading compiler diagnostics"
    nudge me
    if !ask s t namespace context me then return
    let result = receive s t session namespace me
    if data.concluded t then return
    if result.refused && slots[s].result == gateway.SOURCE_CHANGED then {
      say t data.Agent AGENT "Stopped writing. " slots[s].err
      return
    }
    staged = staged || result.staged
    if !on && !staged && slots[s].answer.len == 0 then return
    if !result.refused && slots[s].status > 1 then {
      say t data.Agent AGENT "The G model did not finish: " slots[s].why
      return
    }
    let short = slots[s].status == u32 std.llm.Limit || slots[s].clipped
    if !result.code then {
      if attempt > 0 then break
      if short || slots[s].answer.len == 0 then say t data.Agent AGENT "Generation stopped before a complete answer." "" else say t data.Agent AGENT (answerof s) ""
      return
    }
    if !result.refused && result.checked then {
      if draft > 0 then {
        if short then say t data.Agent AGENT "Generation stopped early. The completed definitions check in your existing draft in " namespace else say t data.Agent AGENT "Updated and checked the definitions in your existing draft in " namespace
        return
      }
      activity t "Committing definitions"
      nudge me
      var message = buffer 128 byte
      request t slots[s].heard (ref message)
      let c = op s gateway.SourceCommit session "" "" AGENT message[0..message.len] me
      data.rediff t
      if c != 0 then say t data.Agent AGENT "The definitions check in the session, but the commit failed: " slots[s].err else if short then say t data.Agent AGENT "Generation stopped early. Committed the completed definitions in " namespace else say t data.Agent AGENT "Checked and committed the definitions in " namespace
      return
    }
    var fix = buffer 1024 byte
    if !result.refused && !result.staged then lines (ref fix) "No complete G definition was received." 1 else {
      lines (ref fix) slots[s].err 5
      lines (ref fix) slots[s].out 5
    }
    if attempt > 0 && data.same (answerof s) (triedanswer s (attempt - 1)) then break
    keep s (answerof s) fix[0..fix.len]
  }
  let why = triedfix s (slots[s].ntries - 1)
  if staged then say t data.Agent AGENT "The generated definitions are in the thread's draft. " why else say t data.Agent AGENT "Could not write the generated G. " why
}

-- Show the editable bodies in a follow-up prompt. A list contains heads
-- and hashes. Show's first paragraph is the definition (real.readshow).
-- Read main first, including when the namespace is larger than one reply.
-- The listing can be clipped before main. Read it by its known name.
fn bodies s int, session str, namespace str, listed arr byte, me ref Me -> arr byte = {
  var context = buffer byte
  readbody s session namespace "main" (ref context) me
  var i = 0
  while i < listed.len && context.len < std.gateway.LONG_TEXT_MAX && !data.concluded slots[s].thread {
    if slots[s].result == std.gateway.SOURCE_CHANGED then break
    let end = real.lineend listed i
    let line = listed[i..end]
    i = end + 1
    if line.len < 68 || line[64] != 32 || !look.ishex line[0..64] then continue
    var kind = 65
    if real.starts line[kind..line.len] "scrub " then kind = kind + 6
    if real.starts line[kind..line.len] "raw " then kind = kind + 4
    let name = real.wordend line kind + 1
    if name >= line.len then continue
    let leaf = line[name..real.wordend line name]
    if !data.same leaf "main" then readbody s session namespace leaf (ref context) me
  }
  for c in listed { push context c }
  copy context[0..context.len]
}

fn readbody s int, session str, namespace str, leaf str, context ref buffer byte, me ref Me = {
  if namespace.len + 1 + leaf.len >= 128 then return
  var full = buffer 128 byte
  data.add128 (ref full) namespace
  push full 46
  data.add128 (ref full) leaf
  if op s std.gateway.SourceShow session "" full "" "" me != 0 then return
  let shown = slots[s].out[0..slots[s].out.len]
  var n = 0
  while n < shown.len && shown[n] != 10 { n = look.min shown.len (real.lineend shown n + 1) }
  for c in shown[0..n] { push context c }
  push context 10
}

type Received = rec
  code bool,
  staged bool,
  checked bool,
  refused bool

-- Submit consecutive ready definitions together when the source cell has
-- been busy. A closed block asks the checker even if the model is still
-- writing. On an error its old id is cancelled before asking for a repair.
-- A free heading is inserted every time it is put. Keep that suffix
-- together until the final put so its heading lands once, in order.
fn receive s int, t int, session str, namespace str, me ref Me -> Received = {
  var stream = Stream { start = -1, comments = -1 }
  var result = Received { }
  var blockstart = -1
  var blockend = 0
  var heading = false
  loop {
    let done = slots[s].answered
    if data.concluded t then break
    let whole = done && slots[s].status == u32 std.llm.Stop && !slots[s].clipped
    let answer = answerof s
    let offset, first = nextdefinition (ref stream) answer done whole
    if first == 0 && !done then {
      while !hear s me { }
    } else {
      if first > 0 then {
        if blockstart < 0 then blockstart = offset
        blockend = offset + first
        while stream.definition {
          let next, count = nextdefinition (ref stream) answer done whole
          if count == 0 then break
          assert next == blockend
          blockend = next + count
        }
      }
      if blockstart < 0 then break
      let closed = !stream.definition || done && stream.line >= answer.len
      if !closed then heading = heading || freeheading answer[offset..blockend]
      if closed || !heading then {
        let start = if closed then blockstart else offset
        result.refused = put s session namespace start (blockend - start) me != 0
        if result.refused then break
        if !rememberroot s then {
          result.refused = true
          break
        }
        result.staged = true
        result.checked = false
        data.rediff t
        if closed then {
          activity t "Checking code"
          nudge me
          result.refused = op s std.gateway.SourceCheck session "" "" "" "" me != 0
          if result.refused then break
          result.checked = true
          blockstart = -1
          heading = false
        }
        activity t (if slots[s].ntries > 0 then "Writing repaired code" else "Writing code")
        nudge me
      }
      if first == 0 then break
    }
  }
  if !slots[s].answered then hangup me
  result.code = stream.code
  result
}

-- A separate comment followed by a blank line can be a free heading in
-- a put. Attached doc comments can be staged with their definition.
fn freeheading text str -> bool = {
  var comment = false
  var i = 0
  while i < text.len {
    let end = real.lineend text i
    while i < end && (text[i] == 32 || text[i] == 9 || text[i] == 13) { i = i + 1 }
    if i == end && comment then return true
    comment = real.starts text[i..end] "--"
    i = end + 1
  }
  comment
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

-- Drop the thread's session when it holds nothing its base does not, since
-- the graph keeps 16 for all of them. The next turn opens it again.
-- Uncommitted edits keep it, and so does an editor in Home, which saves
-- into the session it read. The abort names the draft that was compared,
-- so an edit made since then keeps the session too. A concluded thread has
-- no next turn, so its session is dropped here as well (Slot, over).
fn release s int, me ref Me = {
  let t = slots[s].thread
  let session = data.sessionname t
  if state s (data.refname t) session me != 0 || branch.holds t || editor.phase != editor.Closed && data.same editor.session session then return
  if op s std.gateway.SourceAbort session "" "" "" "" me == 0 then data.touched session
}

-- The serve loop woken to draw what changed and send what was queued.
fn nudge me ref Me = select {
  send me.poke 1 _ => { }
  default => { }
}

fn activity t int, text str = {
  if t < 0 || t >= 64 || data.concluded t then return
  data.activity[t] = buffer 128 byte
  data.add128 (ref data.activity[t]) text
  std.ui.again ()
}

-- A message said in thread t, text and tail, kept, and the thread's
-- changes asked for again.
fn say t int, who data.MessageAuthor, author str, text str, tail str = {
  if data.concluded t then return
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
-- that is open already is refused. Its state is state's answer: an existing
-- draft belongs to the person. Leave its commit or abort to them.
fn prepare s int, t int, r str, session str, me ref Me -> int = {
  use std.gateway
  var base = data.threads[t].origin
  if base.len == 0 then base = look.words "main"
  if op s gateway.SourceHash "" base[0..base.len] "" "" "" me != 0 then base = look.words "main"
  if op s gateway.SourceHash "" r "" "" "" me != 0 then {
    if op s gateway.SourceMerge "" r "" base[0..base.len] "" me != 0 then return -1
  }
  let opened = op s gateway.SourceOpen session r "" "" "" me
  let openerr = slots[s].err
  let found = state s r session me
  if found < 0 && opened != 0 && slots[s].result == gateway.SOURCE_CHANGED then slots[s].err = openerr
  found
}

-- The session on r compared with its base commit, and kept as the slot's
-- draft: 1 for a draft, 0 for a clean session, -1 on error.
-- A session opened before its ref existed belongs to its owner too.
-- All three hashes come from the same source read. The base's commit
-- is immutable, so comparing with its tree can use a subsequent read.
fn state s int, r str, session str, me ref Me -> int = {
  if op s std.gateway.SourceSessions session "" "" "" "" me != 0 then return -1
  let info = slots[s].out[0..slots[s].out.len]
  let n = real.wordend info 0
  if n == info.len || !data.same info[0..n] r then {
    slots[s].err = buffer 1024 byte
    lines (ref slots[s].err) "The source session does not belong to this thread." 1
    return -1
  }
  if info.len < n + 195 then return -1
  let parent = copy info[n + 1..n + 65]
  let root = copy info[n + 66..n + 130]
  let other = info[n + 131..n + 195]
  if !look.ishex parent || !look.ishex root || !look.ishex other then return -1
  if !data.same other real.ZERO_HASH then {
    slots[s].err = buffer 1024 byte
    lines (ref slots[s].err) "Resolve the pending merge before editing this thread." 1
    return -1
  }
  slots[s].draft = real.Draft { look.unhex parent, look.unhex root }
  if data.same parent real.ZERO_HASH then return 1
  if op s std.gateway.SourceHash "" parent "" "" "" me != 0 then return -1
  let basehash = slots[s].out[0..slots[s].out.len]
  if basehash.len >= 64 && data.same root basehash[0..64] then 0 else 1
}

-- A successful PUT returns the new working tree followed by a newline.
fn rememberroot s int -> bool = {
  let out = slots[s].out[0..slots[s].out.len]
  if out.len >= 64 && look.ishex out[0..64] then {
    slots[s].draft.root = look.unhex out[0..64]
    return true
  }
  slots[s].err = buffer 1024 byte
  lines (ref slots[s].err) "The source service did not return the draft's tree hash." 1
  false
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
  if session.len >= 64 || where.len > 64 || name.len >= 128 || other.len >= 128 || text.len > 256 then return false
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
  if !slots[s].over && data.concluded slots[s].thread then return -1
  slots[s].opdone = false
  if !real.queue real.AskOp s "" "" "" then return -1
  nudge me
  while !slots[s].opdone { let _ = hear s me }
  slots[s].result
}

-- The answer as it is so far, or whole once its Done came.
fn answerof s int -> str = slots[s].answer[0..slots[s].answer.len]

-- An answer asked for. A repair goes on in the conversation of the answer it
-- is of, when that came whole, so that the llm cell reads only what is new.
-- Otherwise a conversation is opened. It has the thread's
-- messages earlier turns answered, a person's as the user's,
-- and every agent's, as the assistant's; the person's messages this turn
-- takes, with the source the last is about after it, so that one written
-- during the last turn follows that turn's answer; then each answer this
-- turn tried and the compiler's lines on it. False when the llm cell is
-- gone. A conversation refused meanwhile has its Done in the slot.
fn ask s int, t int, namespace str, context str, me ref Me -> bool = {
  use std.llm
  if !on || data.concluded t then return false
  slots[s].answered = false
  slots[s].status = u32 llm.Stop
  slots[s].answer = buffer ANSWER_MAX byte
  slots[s].clipped = false
  if resume s me then return true
  if let chat = llm.open (clone me.models) then {
    var c = chat
    let whole = tellall s t namespace context (ref c) && llm.answer (ref c) llm.TOKENS_MAX
    me.turns = Some (clone c.turns)
    me.events = Some (clone c.events)
    if !whole then { while !slots[s].answered { let _ = hear s me } }
    return true
  }
  gone ()
  false
}

-- The compiler's lines on the last answer said in the conversation kept
-- with it, and its repair asked for: false when none is kept or it ended.
fn resume s int, me ref Me -> bool = {
  let events = me.idle
  me.idle = None
  let turns = me.turns
  me.turns = None
  if let e = events then if let t = turns then {
    use std.llm
    var c = llm.Chat { turns = t, events = e }
    let repair = repairof s (slots[s].ntries - 1)
    if llm.say (ref c) llm.User repair[0..repair.len] && llm.answer (ref c) llm.TOKENS_MAX then {
      me.turns = Some (clone c.turns)
      me.events = Some (clone c.events)
      return true
    }
  }
  false
}

-- What is said to the model of try k: the compiler's lines on it.
fn repairof s int, k int -> buffer 1200 byte = {
  var repair = buffer 1200 byte
  for c in "The compiler says:\n" { push repair c }
  for c in triedfix s k { push repair c }
  for c in "\nSend the corrected definitions in short blocks." { push repair c }
  repair
}

-- The conversation said, a message at a time: false when it was refused. A
-- message's text is copied first, since a send suspends and the store of
-- texts may grow meanwhile.
fn tellall s int, t int, namespace str, context str, chat ref std.llm.Chat -> bool = {
  use std.llm
  if !llm.say chat llm.System SYSTEM then return false
  let final = lastperson t slots[s].heard
  var nth = 0
  for m in 0..data.messages.len {
    if data.messages[m].thread == t then {
      if data.messages[m].who == data.Person then {
        nth = nth + 1
        if nth <= slots[s].since then if !llm.say chat llm.User (copy data.text m) then return false
      } else if data.messages[m].who == data.Agent then {
        if !llm.say chat llm.Assistant (copy data.text m) then return false
      }
    }
  }
  nth = 0
  for m in 0..final + 1 {
    if data.messages[m].thread == t && data.messages[m].who == data.Person then {
      nth = nth + 1
      if nth > slots[s].since then {
        if m == final then {
          var whole = buffer byte
          for c in "Namespace: " { push whole c }
          for c in namespace { push whole c }
          push whole 10
          for c in context { push whole c }
          push whole 10
          push whole 10
          for c in data.text m { push whole c }
          if !llm.say chat llm.User whole[0..whole.len] then return false
        } else if !llm.say chat llm.User (copy data.text m) then return false
      }
    }
  }
  for k in 0..slots[s].ntries {
    let a = copy triedanswer s k
    if !llm.say chat llm.Assistant a then return false
    let repair = repairof s k
    if !llm.say chat llm.User repair[0..repair.len] then return false
  }
  true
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

-- Byte offsets into the append-only answer. A new declaration, a closing
-- fence or a normal end delimits a put. A clipped tail has no such boundary.
type Stream = rec
  line int,
  start int,
  comments int,
  fence byte,
  width int,
  list bool,
  foreign bool,
  header int,
  depth int,
  definition bool,
  code bool

type Head = enum#u32 Prose#0 | Continued#1 | Defined#2

-- Remember the first byte of a continued header, plus one (zero is none).
-- Parse the logical prefix once on its last line. Only the classifier
-- joins the lines: source puts use the original offsets and untouched bytes.
fn readhead p ref Stream, a str, left int, right int, tagged bool -> Head = {
  let line = a[left..right]
  if p.header == 0 then {
    var n = 0
    while n < line.len && (source.letter line[n] || source.digitish line[n]) { n = n + 1 }
    let word = line[0..n]
    if !declkind word && !data.same word "raw" && !data.same word "scrub" then return Prose
  }
  if continues line then {
    if p.header == 0 then p.header = left + 1
    return Continued
  }
  if p.header == 0 then return if declaration line tagged then Defined else Prose
  var i = p.header - 1
  p.header = 0
  var joined = buffer byte
  while i < left {
    if real.starts a[i..left] "--" then i = real.lineend a i else {
      let c = a[i]
      if c == 10 || c == 13 || c == 9 then push joined 32 else push joined c
      i = i + 1
    }
  }
  for c in line { push joined c }
  if declaration joined[0..joined.len] tagged then Defined else Prose
}

fn declkind word str -> bool = data.same word "fn" || data.same word "type" || data.same word "const" || data.same word "global" || data.same word "persist"

-- The whitespace lang/lex.c skips without inserting a semicolon.
fn linespace c byte -> bool = c == 32 || c == 9 || c == 13

-- Tokens which may end a physical line inside a declaration prefix without
-- inserting a semicolon (lang/lex.c ends_line and lang/parse.c). A root
-- qualifier is part of the following name and cannot be detached from it.
fn continues line str -> bool = {
  var end = 0
  var i = 0
  while i < line.len {
    if real.starts line[i..line.len] "--" then break
    if line[i] == 61 || line[i] == 58 || line[i] == 34 then return false
    if !linespace line[i] then end = i + 1
    i = i + 1
  }
  if end == 0 then return false
  let last = line[end - 1]
  if last == 44 || last == 40 || last == 46 || real.ends line[0..end] "->" then return true
  var start = end
  while start > 0 && (source.letter line[start - 1] || source.digitish line[start - 1]) {
    start = start - 1
  }
  let word = line[start..end]
  declkind word || data.same word "raw" || data.same word "ref" || data.same word "align" || data.same word "section" || data.same word "in"
}

-- A tagged block explicitly requests G checking. For inferred G, require
-- a named definition with a body or a typed storage declaration.
fn declaration line str, tagged bool -> bool = {
  var i = 0
  var start = 0
  loop {
    while i < line.len && (source.letter line[i] || source.digitish line[i]) { i = i + 1 }
    let word = line[start..i]
    while i < line.len && linespace line[i] { i = i + 1 }
    if start == 0 && (data.same word "raw" || data.same word "scrub") then {
      if i == line.len then return tagged && data.same word "raw"
      start = i
      continue
    }
    if !declkind word || start != 0 && !data.same word "fn" then return false
    if tagged then return true
    if i == line.len || !source.letter line[i] && line[i] != 96 then return false
    if data.same word "type" && (line[i] < 65 || line[i] > 90) then return false
    if line[i] == 96 then {
      if !real.starts line[i..line.len] "`use`" then return false
      i = i + 5
    } else {
      while i < line.len && (source.letter line[i] || source.digitish line[i]) { i = i + 1 }
    }
    while i < line.len && linespace line[i] { i = i + 1 }
    if data.same word "global" || data.same word "persist" then return storagetype line[i..line.len]
    while i < line.len {
      if line[i] == 61 then return i + 1 == line.len || line[i + 1] != 61 && line[i + 1] != 62
      if line[i] == 58 || line[i] == 34 || real.starts line[i..line.len] "--" then return false
      i = i + 1
    }
    return false
  }
}

-- A namespace component is a lower name token (lang/parse.c parse_qualifier).
-- The lexer also reads the quoted spelling of the old name `use` as a name.
fn typequalifier word str -> bool = {
  if data.same word "`use`" then return true
  if word[0] < 97 || word[0] > 122 then return false
  let keywords = "fn type rec enum global persist const let var ref copy if then else for in loop while break continue return from match assert panic try go await spawn select default raw asm at align section true false use"
  var i = 0
  while i < keywords.len {
    let end = real.wordend keywords i
    if data.same word keywords[i..end] then return false
    i = end + 1
  }
  true
}

-- The start of the storage type disambiguates an unlabelled G declaration
-- from diagnostics such as "global variable not initialized".
fn storagetype tail str -> bool = {
  if tail.len == 0 then return false
  if tail[0] == 40 then return true
  var end = if tail[0] == 64 then 1 else 0
  var afterword = end
  var leaf = end
  loop {
    leaf = end
    if real.starts tail[end..tail.len] "`use`" then end = end + 5 else {
      if end == tail.len || !source.letter tail[end] || tail[end] == 95 then return false
      end = end + 1
      while end < tail.len && (source.letter tail[end] || source.digitish tail[end]) {
        end = end + 1
      }
    }
    afterword = end
    while afterword < tail.len && linespace tail[afterword] { afterword = afterword + 1 }
    if afterword == tail.len || tail[afterword] != 46 then break
    if !typequalifier tail[leaf..end] then return false
    end = afterword + 1
    while end < tail.len && linespace tail[end] { end = end + 1 }
  }
  let rest = tail[afterword..tail.len]
  if rest.len > 0 && rest[0] == 58 then return false
  if tail[leaf] >= 65 && tail[leaf] <= 90 then return true
  for kind in 0..2 {
    let types = if kind == 0 then "int byte float bool i8 i16 i32 u16 u32 u64 f32 cell str" else "view slice ref link opt packed cap wchan rchan task prog obj opened arr buffer"
    var i = 0
    while i < types.len {
      let next = real.wordend types i
      if data.same tail[0..end] types[i..next] then {
        if kind == 1 then return rest.len > 0
        if rest.len == 0 || rest[0] == 61 || rest[0] == 59 || real.starts rest "--" then return true
        var nextword = 0
        while nextword < rest.len && source.inword rest nextword { nextword = nextword + 1 }
        let attribute = rest[0..nextword]
        return data.same attribute "align" || data.same attribute "section" || data.same attribute "in"
      }
      i = next + 1
    }
  }
  false
}

-- The next definition starts outside the parentheses, brackets and braces
-- of its predecessor. Quoted strings and comments can contain any of them.
fn groupdepth before int, line str -> int = {
  var depth = before
  var quoted = false
  var i = 0
  while i < line.len {
    let c = line[i]
    if c == 34 then quoted = !quoted else if quoted then {
      if c == 92 then i = i + 1
    } else if real.starts line[i..line.len] "--" then break else if c == 40 || c == 91 || c == 123 then depth = depth + 1 else if (c == 41 || c == 93 || c == 125) && depth > 0 then depth = depth - 1
    i = i + 1
  }
  depth
}

-- Indented examples under a Markdown list item belong to the conversation.
fn listitem line str -> bool = {
  if line.len == 0 then return false
  var e = 1
  if line[0] != 45 && line[0] != 43 && line[0] != 42 then {
    e = 0
    while e < line.len && e < 9 && line[e] >= 48 && line[e] <= 57 { e = e + 1 }
    if e == 0 || e == line.len || line[e] != 46 && line[e] != 41 then return false
    e = e + 1
  }
  e == line.len || line[e] == 32 || line[e] == 9
}

-- A continued header after a definition already delimited its
-- predecessor. Finish reading its prefix without another split.
fn nextdefinition p ref Stream, a str, done bool, whole bool -> int, int = {
  while p.line < a.len {
    let first = p.line
    var e = first
    while e < a.len && a[e] != 10 { e = e + 1 }
    if e == a.len && !done then return 0, 0
    p.line = if e < a.len then e + 1 else e
    var left = first
    var right = e
    var indent = 0
    while left < right && (a[left] == 32 || a[left] == 9) {
      indent = indent + (if a[left] == 9 then 4 - indent % 4 else 1)
      left = left + 1
    }
    while right > left && (a[right - 1] == 32 || a[right - 1] == 9 || a[right - 1] == 13) {
      right = right - 1
    }
    let line = a[left..right]
    let old = p.start
    var width = 0
    if p.width == 0 then {
      if line.len > 0 && indent == 0 then p.list = false
      if listitem line then p.list = true
      if p.list && !p.definition then {
        p.header = 0
        p.depth = 0
        p.comments = -1
        continue
      }
    }
    let fence = line
    if fence.len >= 3 && (fence[0] == 96 || fence[0] == 126) then {
      while width < fence.len && fence[width] == fence[0] { width = width + 1 }
    }
    if width >= 3 && p.width == 0 && indent <= 3 then {
      p.fence = fence[0]
      p.width = width
      var tag = width
      while tag < line.len && (line[tag] == 32 || line[tag] == 9) { tag = tag + 1 }
      var end = tag
      while end < line.len && line[end] != 32 && line[end] != 9 { end = end + 1 }
      let nested = indent > 0
      let g = !nested && (data.same line[tag..end] "g" || data.same line[tag..end] "G")
      p.foreign = nested || tag < line.len && !g
      p.code = p.code || g
      p.start = if g then p.line else -1
      p.comments = -1
      p.header = 0
      p.depth = 0
      p.definition = false
      if old >= 0 && first > old then return old, first - old
    } else if p.width > 0 && width >= p.width && width == fence.len && fence[0] == p.fence && indent <= 3 then {
      p.width = 0
      p.foreign = false
      p.start = -1
      p.comments = -1
      p.header = 0
      p.depth = 0
      p.definition = false
      if old >= 0 && first > old then return old, first - old
    } else if p.foreign || line.len == 0 then {
      continue
    } else if real.starts line "--" then {
      if p.depth == 0 && p.header == 0 && p.comments < 0 then p.comments = first
    } else {
      if p.header > 0 && p.definition then {
        p.depth = groupdepth p.depth line
        if !continues line then p.header = 0
        continue
      }
      var head = Prose
      if p.header > 0 || p.depth == 0 && (left == first || p.width > 0 && !p.definition) then head = readhead p a left right (p.width > 0 && p.start >= 0)
      p.depth = if p.start >= 0 || head != Prose then groupdepth p.depth line else 0
      if head == Continued && !p.definition then {
        if p.comments < 0 then p.comments = first
      } else if head != Prose then {
        let start = if p.comments >= 0 then p.comments else first
        let split = p.definition
        if split || old < 0 then p.start = start
        p.definition = true
        p.code = true
        p.comments = -1
        if split then return old, start - old
      } else {
        if p.width > 0 && p.start < 0 then p.foreign = true
        p.comments = -1
      }
    }
  }
  let old = p.start
  if whole && old >= 0 && old < a.len then {
    p.start = -1
    return old, a.len - old
  }
  0, 0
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

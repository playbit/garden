-- sys.home.answers: Home's answers to the thread requests an agent outside
-- asks of the agent port and the gateway sends on (src/std/gateway.g, "Home's
-- threads"; docs/home.md 3), from the store of threads in sys.home.data.
-- All but the last are served at once, from the tables. None asks the
-- gateway for anything meanwhile: it holds Home's own requests until the
-- answer's DONE, so a wait for one would never end. A request Home cannot
-- serve, a thread that is none, a Say on main or stable, a name or a
-- summary too long, is answered with DONE -1 (SYS_E_INVALID).
--
--   THREADS       a THREAD a thread, its number, state, messages, how many
--                 of the person's wait for an agent, none of those before
--                 their last Stop (and none while the G model answers
--                 them, sys.home.llm), name, summary, ref
--                 (data.refname), session (data.sessionname) and the branch
--                 it was started from (Thread.origin); DONE with the count.
--                 A project's branch has no ref and no session, and its
--                 messages wait only while agents may edit its files, whoever
--                 answers the other threads
--   THREAD_READ   the thread's messages from the first asked, as many as
--                 asked at most; DONE with the number after the last sent
--   THREAD_SAY    an agent's message or a note appended and the store
--                 committed, the thread's changes asked again after an
--                 agent's; DONE with the message's number in the thread, or
--                 -1 when the store has no room, which the panel says, or
--                 when the person stopped the agent there and has not
--                 written since
--   THREAD_SET    the thread's name, 1 to 63 bytes, or its summary, at most
--                 255, kept; or, kept nowhere, the agent that answers the
--                 threads, at most 31 bytes, which a thread's first note
--                 names once the agent answered there, or what the agent
--                 does in an open thread now, at most 127, which the foot
--                 of its conversation says; either empty for none; or why
--                 one of the providers cannot answer, at most 127, which
--                 the conversations that chose it say; DONE 0
--   THREAD_FILES  the files of a project's branch, listed, read and saved by
--                 the project's cell while a person allows it (sys.home.agents),
--                 and a G file in the standard layout (sys.home.tests)
--   THREAD_TESTS  tests of that branch, run at one revision while a person
--                 allows that too, their results, and the request that a
--                 person reviews a tested revision (sys.home.tests)
--
-- The agent and the activities are what the agents' side says, from the
-- moment it says it until it says otherwise, and not kept: Home started
-- again knows of no agent until one is named again. While the G model
-- answers, it is the agent, and a name said from outside is not taken.

fn serve g ref std.gateway.Gateway, a std.gateway.Asked = {
  use std.gateway
  agents.abandon g
  tests.abandon g
  match a {
    gateway.Threads => threads g
    gateway.Read q => read g q
    gateway.Say q text => say g q text
    gateway.Set q text => set g q text
    gateway.Files q text => agents.serve g q text
    gateway.Tests q text => tests.serve g q text
  }
}

-- Every thread as a THREAD, then DONE with the count. None waits for an
-- agent while the G model answers them, nor one whose turn has not ended,
-- after the model went, since the turn may still change its session. A
-- project's conversation is named after its first words, so without a grant
-- its name stays here.
fn threads g ref std.gateway.Gateway = {
  for t in 0..data.threads.len {
    let th = data.threads[t]
    let bound = th.state == data.Project
    let r = if bound then buffer 64 byte else data.refname t
    let s = if bound then buffer 64 byte else data.sessionname t
    let waits = if bound then if agents.gate t == 0 then data.waiting t else 0 else if llm.on || llm.running t then 0 else data.waiting t
    let hidden = bound && agents.gate t != 0
    let name = if hidden then "" else th.name[0..th.name.len]
    let summary = if hidden then "" else th.summary[0..th.summary.len]
    let origin = if hidden then "" else th.origin[0..look.fit th.origin 63]
    if !std.gateway.thread g (u32 t) (state th.state) (u32 (data.count t)) (u32 waits) name summary r s origin (if bound then agents.chosenby th.filesystem th.branch else std.gateway.Claude) then print "home: thread " t " was not sent to the gateway\n"
  }
  done g std.gateway.MsgThreads data.threads.len
}

-- A thread's state as the gateway says it (THREAD_*).
fn state s data.ThreadState -> std.gateway.ThreadState = match s {
  data.Branch => std.gateway.ThreadBranch
  data.Open => std.gateway.ThreadOpen
  data.Landed => std.gateway.ThreadLanded
  data.Discarded => std.gateway.ThreadDiscarded
  data.Project => std.gateway.ThreadOpen
}

-- A message's author as the gateway says it (WHO_*).
fn who w data.MessageAuthor -> std.gateway.Author = match w {
  data.Person => std.gateway.AuthorPerson
  data.Agent => std.gateway.AuthorAgent
  data.Note => std.gateway.AuthorNote
  data.Card => std.gateway.AuthorCard
  data.Stop => std.gateway.AuthorStop
}

-- The thread's messages from q.first, q.max at most, each its number in
-- the thread, then DONE with the number after the last sent.
-- The number after the last message sent, or, when none was, the
-- number a next read starts at: the first asked for, but never past the
-- thread's end, so that a reader who asked too far finds what comes.
fn read g ref std.gateway.Gateway, q std.gateway.ThreadRead = {
  let t = int q.thread
  if t >= data.threads.len || data.threads[t].state == data.Project && agents.gate t != 0 then {
    done g std.gateway.MsgThreadRead (-1)
    return
  }
  var sequence = 0
  var sent = 0
  for m in 0..data.messages.len {
    if data.messages[m].thread == t then {
      if sequence >= int q.first && sent < int q.max then {
        let g2 = data.messages[m]
        if !std.gateway.threadmessage g q.thread (u32 sequence) (who g2.who) g2.author (copy data.text m) then print "home: message " sequence " of thread " t " was not sent to the gateway\n"
        sent = sent + 1
      }
      sequence = sequence + 1
    }
  }
  done g std.gateway.MsgThreadRead (if sent > 0 then int q.first + sent else look.min (int q.first) sequence)
}

-- An agent's message or a note appended to an open or archived thread,
-- under the author's name, "Agent" for an agent that gave none.
-- An author's name is at most 31 bytes, what a THREAD_MESSAGE's field
-- holds before its zero (std.gateway.threadmessage).
fn say g ref std.gateway.Gateway, q std.gateway.ThreadSay, text str = {
  use std.gateway std.ui
  let t = int q.thread
  if t >= data.threads.len || data.threads[t].state == data.Branch || !views.open t || q.who != u32 gateway.AuthorAgent && q.who != u32 gateway.AuthorNote || data.stopped t then {
    done g gateway.MsgThreadSay (-1)
    return
  }
  let n = data.count t
  let w = if q.who == u32 gateway.AuthorAgent then data.Agent else data.Note
  var author = buffer 32 byte
  for c in gateway.authorname q { push author c }
  if !oneline author[0..author.len] || author.len > 31 then {
    done g gateway.MsgThreadSay (-1)
    return
  }
  if author.len == 0 then for c in if w == data.Agent then "Agent" else "Home" { push author c }
  if !data.post t w 0 author text then {
    print "home: a message of thread " t " was refused: the store is full\n"
    done g gateway.MsgThreadSay (-1)
    ui.again ()
    return
  }
  data.save ()
  if w == data.Agent && data.threads[t].state != data.Project then data.rediff t
  ui.again ()
  done g gateway.MsgThreadSay n
}

-- Whether s is one line: no control character in it. A thread's name,
-- its summary and a message's author are each shown in a line, here and
-- by garden thread list, so none may hold a newline.
fn oneline s str -> bool = {
  for i in 0..s.len {
    if s[i] < 32 || s[i] == 127 || std.text.line_break.separator s i > 0 then return false
  }
  true
}

-- A thread's name or summary set, or the agent, a thread's activity or
-- whether a provider can answer.
fn set g ref std.gateway.Gateway, q std.gateway.ThreadSet, text str = {
  use std.gateway
  let t = int q.thread
  if q.which == u32 gateway.ThreadAgent || q.which == u32 gateway.ThreadActivity || q.which == u32 gateway.ThreadProvider then {
    told g q text
    return
  }
  let name = q.which == u32 gateway.ThreadName
  let ok = t < data.threads.len && data.threads[t].state != data.Branch && views.open t && text.len > 0 && oneline text && (name && text.len < 64 || q.which == u32 gateway.ThreadSummary && text.len < 256)
  if !ok then {
    done g gateway.MsgThreadSet (-1)
    return
  }
  if name then {
    data.threads[t].name = buffer 64 byte
    data.add (ref data.threads[t].name) text
  } else {
    data.threads[t].summary = buffer 256 byte
    data.addsummary (ref data.threads[t].summary) text
  }
  data.save ()
  std.ui.again ()
  done g gateway.MsgThreadSet 0
}

-- The agent named, on thread 0, or an open thread's activity, each one
-- line and empty for none; the window described anew when it changed. What
-- an agent that the person stopped still does is not shown. An activity is
-- cleared for any thread, so that one whose thread was merged or discarded
-- under the agent can still be taken away.
-- While the G model answers this Home's threads, it is the agent, and a
-- name told from outside is not taken.
fn told g ref std.gateway.Gateway, q std.gateway.ThreadSet, text str = {
  use std.gateway std.ui
  let t = int q.thread
  let agent = q.which == u32 gateway.ThreadAgent
  if q.which == u32 gateway.ThreadProvider then {
    let known = oneline text && t < agents.PROVIDERS && text.len < 128
    if known && !(agents.ready[t].told && data.same agents.ready[t].why text) then {
      agents.ready[t] = agents.Ready { told = true }
      data.add128 (ref agents.ready[t].why) text
      ui.again ()
    }
    return done g gateway.MsgThreadSet (if known then 0 else -1)
  }
  let ok = oneline text && (agent && t == 0 && text.len < 32 || !agent && t < data.threads.len && (text.len == 0 || data.threads[t].state == data.Open || agents.gate t == 0) && text.len < 128)
  if !ok then {
    done g gateway.MsgThreadSet (-1)
    return
  }
  if agent && llm.on then { } else if agent && !data.same data.agent text then {
    data.agent = buffer 64 byte
    data.add (ref data.agent) text
    ui.again ()
  } else if !agent && !(text.len > 0 && data.stopped t) && !data.same data.activity[t] text then {
    data.activity[t] = buffer 128 byte
    data.add128 (ref data.activity[t]) text
    ui.again ()
  }
  done g gateway.MsgThreadSet 0
}

fn done g ref std.gateway.Gateway, request std.gateway.MessageKind, result int = if !std.gateway.finish g request result then print "home: the answer to a thread request was not sent: the gateway is gone\n"

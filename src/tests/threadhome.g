-- tests.threadhome: a home that keeps threads for an agent outside
-- (docs/home.md 3; gateway): started as the home it holds three threads
-- in memory, main, stable and an open one started from stable, whose two
-- messages are a note and the person's, which waits, and serves the thread requests the
-- gateway sends on from the agent port, garden thread's and garden mcp's,
-- a line each; with each it asks the gateway for the cells, as a home
-- does beside an agent, and says how many when they come, after the
-- gateway relayed its answer; it takes the agent's name and a thread's
-- activity, which the agent service says, and prints them. It runs until
-- the run ends, and draws
-- nothing: the compositor holds it as a client that never draws. Started
-- as any other cell it says that it has no Channel and exits. As the home
-- of a test line:
-- _build/garden boot offscreen=1 incognito=1 compositor=0 gateway=1
-- home=2 gpu=3 _build/apps/compositor.g.bin _build/apps/gateway.bin
-- _build/tests/threadhome.g.bin _build/apps/gpu.bin
-- then garden thread list, read 2, say 2 <text>, read 2 2, name 2 <text>.
-- run: threadhome: a home, with three threads
-- run: threadhome: threads: 3
-- run: threadhome: cells: <n>, asked beside request 1 of 1
-- run: threadhome: read thread 2 from 0: 2 messages
-- run: threadhome: cells: <n>, asked beside request 2 of 2
-- run: threadhome: say thread 2, agent Claude: message 2
-- run: threadhome: cells: <n>, asked beside request 3 of 3
-- run: threadhome: refused a read of thread 9
-- And beside the agent service, garden boot without service=0:
-- run: threadhome: the agent is Claude (6 bytes)
-- run: threadhome: the activity of thread 2 is reading the thread (18 bytes)
-- With home= and no gateway= on the line:
-- run: threadhome: a home, with no gateway
-- And as a client, without home= or loaded:
-- run: threadhome: no Channel to a gateway: this cell is not the home

type Thread = rec
  state u32,
  name str,
  summary str,
  branch str,
  origin str

type Message = rec
  thread u32,
  who u32,
  author str,
  text str

fn main = {
  if let opened = gateway.open () then {
    var h = opened
    if let held = h.gateway then {
      var g = held
      serve g
    } else print "threadhome: a home, with no gateway\n"
  } else print "threadhome: no Channel to a gateway: this cell is not the home\n"
}

fn serve g ref gateway.Gateway = {
  var threads = buffer Thread
  push threads Thread { state = gateway.THREAD_BRANCH, name = "main", summary = "where threads land", branch = "main" }
  push threads Thread { state = gateway.THREAD_BRANCH, name = "stable", summary = "what Promote moved", branch = "stable" }
  push threads Thread { state = gateway.THREAD_OPEN, name = "A darker title bar", summary = "the person wants the title bar darker", branch = "thread-2", origin = "stable" }
  var messages = buffer Message
  push messages Message { thread = 2, who = gateway.WHO_NOTE, author = "Home", text = "Started from stable." }
  push messages Message { thread = 2, who = gateway.WHO_PERSON, author = "Rasmus", text = "Make the title bar a little darker." }
  print "threadhome: a home, with three threads\n"
  var cells = 0
  var asked = 0
  var answered = 0
  while true {
    let m = try recv g.inbox
    if let a = gateway.asked m then {
      try gateway.cells g
      asked = asked + 1
      match a {
        gateway.Threads => list g threads[0..threads.len] messages[0..messages.len]
        gateway.Read q => read g q threads.len messages[0..messages.len]
        gateway.Say q text => {
          if q.thread < 2 || int q.thread >= threads.len || q.who != gateway.WHO_AGENT && q.who != gateway.WHO_NOTE then refuse g gateway.THREAD_SAY "say" q.thread else {
            let n = count messages[0..messages.len] q.thread
            let author = gateway.authorname q
            push messages Message { thread = q.thread, who = q.who, author = author, text = text }
            print "threadhome: say thread " q.thread ", " (who q.who) " "
            printbytes author
            print ": message " n "\n"
            try gateway.finish g gateway.THREAD_SAY n
          }
        }
        gateway.Set q text => {
          let i = int q.thread
          if q.which == gateway.THREAD_AGENT then {
            print "threadhome: the agent is "
            printbytes text
            print " (" text.len " bytes)\n"
            try gateway.finish g gateway.THREAD_SET 0
          } else if q.which == gateway.THREAD_ACTIVITY && i < threads.len then {
            print "threadhome: the activity of thread " i " is "
            printbytes text
            print " (" text.len " bytes)\n"
            try gateway.finish g gateway.THREAD_SET 0
          } else {
            let ok = i < threads.len && (q.which == gateway.THREAD_NAME && text.len < 64 || q.which == gateway.THREAD_SUMMARY && text.len < 256)
            if !ok then refuse g gateway.THREAD_SET "set" q.thread else {
              if q.which == gateway.THREAD_NAME then threads[i].name = text else threads[i].summary = text
              print "threadhome: set the " (if q.which == gateway.THREAD_NAME then "name" else "summary") " of thread " i "\n"
              try gateway.finish g gateway.THREAD_SET 0
            }
          }
        }
      }
    } else {
      if let c = gateway.cell m then cells = cells + 1
      if let d = gateway.done m then {
        answered = answered + 1
        print "threadhome: cells: " cells ", asked beside request " answered " of " asked "\n"
        cells = 0
      }
      if let e = gateway.fault m then {
        print "threadhome: FAILED: the gateway refused a request of type " e.kind ", reason " e.reason "\n"
        exit 1
      }
    }
  }
}

-- A request refused, with DONE SYS_E_INVALID.
fn refuse g ref gateway.Gateway, request u32, what str, thread u32 = {
  print "threadhome: refused a " what " of thread " thread "\n"
  try gateway.finish g request (-1)
}

-- Every thread as a THREAD, then DONE with the count.
fn list g ref gateway.Gateway, threads view Thread, messages view Message = {
  for i in 0..threads.len {
    let t = threads[i]
    let n = count messages (u32 i)
    let w = waiting messages (u32 i)
    try gateway.thread g (u32 i) t.state (u32 n) (u32 w) t.name t.summary t.branch (if i < 2 then "" else "thread-2-work") t.origin
  }
  print "threadhome: threads: " threads.len "\n"
  try gateway.finish g gateway.THREADS threads.len
}

-- The thread's messages from q.first, q.max at most, then DONE with the
-- sequence number after the last sent.
fn read g ref gateway.Gateway, q gateway.ThreadRead, threads int, messages view Message = {
  if int q.thread >= threads then {
    refuse g gateway.THREAD_READ "read" q.thread
    return
  }
  var sequence = 0
  var sent = 0
  for m in messages {
    if m.thread == q.thread then {
      if sequence >= int q.first && sent < int q.max then {
        try gateway.threadmessage g m.thread (u32 sequence) m.who m.author m.text
        sent = sent + 1
      }
      sequence = sequence + 1
    }
  }
  print "threadhome: read thread " q.thread " from " q.first ": " sent " messages\n"
  try gateway.finish g gateway.THREAD_READ (int q.first + sent)
}

-- The thread's messages.
fn count messages view Message, thread u32 -> int = {
  var n = 0
  for m in messages { if m.thread == thread then n = n + 1 }
  n
}

-- The person's messages after the last of an agent's in the thread.
fn waiting messages view Message, thread u32 -> int = {
  var n = 0
  for m in messages {
    if m.thread == thread && m.who == gateway.WHO_PERSON then n = n + 1
    if m.thread == thread && m.who == gateway.WHO_AGENT then n = 0
  }
  n
}

fn who w u32 -> str = if w == gateway.WHO_AGENT then "agent" else if w == gateway.WHO_NOTE then "note" else if w == gateway.WHO_PERSON then "person" else "card"

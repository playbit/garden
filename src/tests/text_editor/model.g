-- A scripted llm= that queues as sys.llm does, for a thread of Home's and
-- a text editor at once. Conversations and their queue are sys.llm's
-- own code. An answer to Home waits until another program waits behind it,
-- then a while more, and goes on although that program may leave. The editor's
-- instruction says how its answer goes. tests/editor-rewrite.py drives both.
fn main boot rchan sys.llm.Grant = {
  var grant = try recv boot
  let reader = grant.opens
  let opens = try reader
  let wake, jobs = channel int 1
  let _ = spawn coro engine jobs
  sys.llm.loaded = true
  sys.llm.accept opens wake
}

fn engine jobs rchan int -> int = {
  for _ in jobs {
    loop {
      let job = if let j = sys.llm.nextjob () then j else break
      play job
    }
  }
  0
}

-- The conversation's last message.
fn last j ref sys.llm.Job -> buffer 65536 byte = {
  use sys.llm
  var text = buffer 65536 byte
  let m = llm.messages[j.place * llm.MESSAGES_MAX + llm.places[j.place].messages - 1]
  let base = j.place * llm.CONVERSATION_MAX + m.start
  for b in llm.texts[base..base + m.len] { push text b }
  text
}

fn says text str, want str -> bool = sys.home.source.contains text want

fn others -> int = {
  var n = 0
  for i in 0..sys.llm.PLACES { if sys.llm.places[i].order != 0 then n = n + 1 }
  n - 1
}

fn play job sys.llm.Job = {
  use sys.llm std.time
  var j = job
  let ask = last (ref j)
  assert llm.begin j.place std.llm.Assistant
  if says ask "Namespace:" then {
    if !llm.piece (ref j) "The thread's " then return
    while others () == 0 { time.sleep 50ms }
    print "model: another program waits\n"
    time.sleep 4sec
    if says ask "and leave" then {
      while others () > 0 { time.sleep 50ms }
      print "model: it left the queue\n"
    }
    if llm.piece (ref j) "answer is whole." then llm.finish (ref j) std.llm.Stop "" 1 1
    return
  }
  assert says ask "Passage:\noffset_minutes = "
  if says ask "Instruction: fail" then return llm.finish (ref j) std.llm.Failed "asked to fail" 0 0
  if says ask "Instruction: late" then {
    if !llm.piece (ref j) "offset_minutes" then return
    time.sleep 6sec
    return llm.finish (ref j) std.llm.Failed "asked to fail late" 0 0
  }
  if says ask "Instruction: binary" then {
    let _ = llm.piece (ref j) "a\0b"
    while llm.mine (ref j) { time.sleep 50ms }
    return
  }
  if says ask "Instruction: empty" then {
    if llm.piece (ref j) "\n \n" then llm.finish (ref j) std.llm.Stop "" 1 1
    return
  }
  if says ask "Instruction: fenced" then {
    if llm.piece (ref j) "```g\noffset_minutes = 90\n```" then llm.finish (ref j) std.llm.Stop "" 1 1
    return
  }
  if says ask "Instruction: huge" then {
    while llm.piece (ref j) "all work and no play " { }
    print "model: the editor took no more\n"
    return
  }
  if !llm.piece (ref j) "\noffset_minutes" then return
  if says ask "Instruction: cut" then return llm.finish (ref j) std.llm.Limit "" 1 1
  if says ask "Instruction: hold" then {
    while llm.mine (ref j) { time.sleep 50ms }
    print "model: the editor dropped its answer\n"
    return
  }
  time.sleep 2sec
  if llm.piece (ref j) " = 60\n" then llm.finish (ref j) std.llm.Stop "" 1 1
}

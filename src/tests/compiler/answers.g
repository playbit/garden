-- A compiler that answers as the program it is given asks, for
-- tests/compiler/jobs.py. No answer here is one to accept.
type Handle = rec memory cap Memory

type Job = rec input cap Memory, reply wchan Handle

fn asked input str, what str -> bool = {
  for i in 0..input.len - what.len {
    if sys.compiler.lex.same input[i..i + what.len] what then return true
  }
  false
}

-- A writable handle queued behind the answer outlives this cell.
fn main job Job = {
  let input = map slice byte job.input
  if asked input "job silent" then return
  let fault = asked input "job fault"
  if fault || asked input "job words" then {
    var words = arr 4000 byte
    for i in 0..words.len { words[i] = "w"[0] }
    words[0] = "<"[0]
    words[words.len - 1] = ">"[0]
    assert sendraw job.reply words[0..words.len] None
    if fault then panic "late fault\n"
    return
  }
  let past = asked input "job past"
  var output = try memcreate (if past then 0x500000 else 4096)
  var reply = clone job.reply
  var header = arr 8 byte
  let size = if asked input "job zero" then 0 else if past then 0x400001 else if asked input "job long" then 4097 else 64
  store header 0 (u32 size)
  let n = if asked input "job header" then 8 else 4
  if asked input "job shared" then assert std.mailbox.share reply header[0..n] output >= 0
  else assert sendraw reply header[0..n] (Some (clone output))
  if asked input "job stuck" then { loop { std.time.sleep 1000ms } }
  if asked input "job writer" then try send reply Handle { output }
}

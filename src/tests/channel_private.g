-- run: channel_private: ok
-- Keep the helpers in a root with no exported ends. tests.channel_cancel
-- also calls them with ends shared by another cell.
fn main = {
  let a, b = channel int
  channel_cancel.immediate a b
  let c, d = channel int 1
  channel_cancel.buffered c d
  let tx, rx = channel Loop
  select {
    send tx Loop { reader = Some (clone rx) } ok => assert !ok
    default => panic "self reader waited for a receiver"
  }
  let task = spawn coro offer (clone tx)
  var m = try recv rx
  try await task
  let w = m.writer
  drop tx
  let t = spawn coro finish (try w)
  let _ = try recv rx
  try await t
  if let _ = recv rx then panic "last writer retained"
  print "channel_private: ok\n"
}

type Loop = rec reader opt rchan Loop, writer opt wchan Loop

fn offer tx wchan Loop = try send tx Loop { writer = Some (clone tx) }
fn finish tx wchan Loop = try send tx Loop { }

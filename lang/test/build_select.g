-- expect: ok
-- run: select: default
-- run: select: recv 1
-- run: select: send
-- run: select: value 2
-- run: select: ok
-- select (lang.md 4): default when no case is ready; a park on a recv case
-- and a send case at once, completed by the feeder's send; the send case
-- completed by the feeder's recv; select as a value.
fn feeder a wchan int, b rchan int = { try send a 1; let v = try recv b; assert v == 10 }
fn main = {
  let atx, arx = channel int
  let btx, brx = channel int
  select { recv arx _ => panic "select: a value\n"; default => print "select: default\n" }
  let f = spawn coro feeder atx brx
  select { recv arx v => print "select: recv " (try v) "\n"; send btx 10 _ => panic "select: sent\n" }
  select { recv arx _ => panic "select: a value\n"; send btx 10 ok => { try ok; print "select: send\n" } }
  try await f
  let ctx, crx = channel int 1
  try send ctx 2
  let picked = select { recv crx v => (try v); default => 0 }
  print "select: value " picked "\n"
  print "select: ok\n"
  exit 0
}

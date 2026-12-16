-- expect: ok
-- The concurrency forms together (lang.md 4): spawn coro, await of one and of two,
-- channels with their two handles, clone, send, recv, drop, for over an rchan,
-- select, try on a bool and on an opt; endpoint, decode and sendraw; and
-- the actor forms: spawn cell and the cell handle it gives.
type Msg = enum Ping n int | Pong n int
fn fetch name str -> int = { let tx, rx = channel int 1; try send tx name.len; try recv rx }
fn worker jobs rchan int, results wchan int = { for v in jobs { try send results (v * 10) } }
fn main incoming cap Mailbox = {
  let a = spawn coro fetch "info_a"
  let b = spawn coro fetch "info_b"
  let x, y = await a, b
  print (try x) "\n"
  print (try y) "\n"
  let jobs, work = channel int
  let done, results = channel int 16
  let _ = try spawn cell worker (clone work) (clone done)
  try send jobs 3
  let r = try recv results
  assert r == 30
  drop jobs
  let out, inbox = std.mailbox.split Msg incoming
  if let m = recv inbox then match m { Ping n => try send out (Pong { n + 1 }); Pong n => print "pong " n "\n" } else exit 1
  let picked = select { recv work v => (try v); send done 1 _ => 0; default => 1 }
  let ok = send done 1
  if ok then print "sent\n"
  let t = spawn coro worker (clone work) (clone done)
  try await t
  let mem = try memcreate 4096
  let bytes = try map mem
  let decoded = decode Msg bytes
  if decoded then print "a message\n"
  let sent = sendraw done bytes None
  print picked " " sent "\n"
  exit 0
}

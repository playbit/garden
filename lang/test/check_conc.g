-- expect: ok
-- build: E029 main:8 Actor spawn (A7)
-- build: E029 main:8 Actor cell (A7)
-- build: E029 main:13 Actor endpoint (A7)
-- build: E029 main:21 Actor decode (A7)
-- build: E029 main:23 Actor sendraw (A7)
-- The concurrency forms together (lang.md 4): go, await of one and of two,
-- channels with their two handles, clone, send, recv, drop, for over an rchan,
-- select, try on a bool and on an opt; and the actor forms of A7, which
-- build refuses: spawn, endpoint, decode, sendraw.
type Msg = enum Ping n int | Pong n int;
fn fetch name view byte -> int = { let tx, rx = channel int 1; try send tx name.len; try recv rx; };
fn worker jobs rchan int, results wchan int = { for v in jobs { try send results (v * 10); }; };
fn main = {
  let a = go fetch "info_a";
  let b = go fetch "info_b";
  let x, y = await a, b;
  print (try x) "\n";
  print (try y) "\n";
  let jobs, work = channel int;
  let done, results = channel int 16;
  let w = spawn worker (clone work) (clone done);
  try send jobs 3;
  let r = try recv results;
  assert r == 30;
  drop jobs;
  let out, inbox = endpoint Msg;
  if let m = recv inbox then match m { Ping n => try send out (Pong { n + 1 }); Pong n => print "pong " n "\n"; } else exit 1;
  let picked = select { recv work v => v; send done 1 => 0; default => 1; };
  let ok = send done 1;
  if ok then print "sent\n";
  let t = go worker (clone work) (clone done);
  try await t;
  let bytes = map (memcreate 4096);
  let decoded = decode Msg bytes;
  if decoded then print "a message\n";
  let sent = sendraw done bytes None;
  print picked " " sent "\n";
  exit 0;
};

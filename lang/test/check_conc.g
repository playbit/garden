-- expect: ok
-- build: E029 main:8 Actor spawn (A7)
-- build: E029 main:8 Actor cell (A7)
-- build: E029 main:13 Actor endpoint (A7)
-- build: E029 main:21 Actor decode (A7)
-- build: E029 main:23 Actor sendraw (A7)
-- The concurrency forms together (lang.md 4): go, await of one and of two,
-- channels, send, recv, close, for over a channel, select, try on a bool
-- and on an opt; and the actor forms of A7, which build refuses: spawn,
-- endpoint, decode, sendraw.
type Msg = enum Ping n int | Pong n int;
fn fetch name view byte -> int = { let ch = channel int 1; try send ch name.len; try recv ch; };
fn worker jobs chan int, results chan int = { for v in jobs { try send results (v * 10); }; };
fn main = {
  let a = go fetch "info_a";
  let b = go fetch "info_b";
  let x, y = await a, b;
  print (try x) "\n";
  print (try y) "\n";
  let jobs = channel int;
  let results = channel int 16;
  let w = spawn worker jobs results;
  try send jobs 3;
  let r = try recv results;
  assert r == 30;
  close jobs;
  let ch = endpoint Msg;
  if let m = recv ch then match m { Ping n => try send ch (Pong { n + 1 }); Pong n => print "pong " n "\n"; } else exit 1;
  let picked = select { recv jobs v => v; send results 1 => 0; default => 1; };
  let ok = send jobs 1;
  if ok then print "sent\n";
  let t = go worker jobs results;
  try await t;
  let bytes = map (memcreate 4096);
  let decoded = decode Msg bytes;
  if decoded then print "a message\n";
  let sent = sendraw jobs bytes None;
  print picked " " sent "\n";
  exit 0;
};

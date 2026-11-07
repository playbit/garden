-- expect: ok
-- build: E028 main:1 Coroutine go (A6)
-- build: E028 main:1 Coroutine task arr byte (A6)
-- build: E028 main:2 Coroutine go (A6)
-- build: E028 main:2 Coroutine task arr byte (A6)
-- build: E028 main:3 Coroutine await (A6)
-- build: E027 main:3 Growable arr byte (A5)
-- build: E028 main:6 Coroutine channel (A6)
-- build: E028 main:6 Coroutine chan int (A6)
-- build: E028 main:7 Coroutine channel (A6)
-- build: E028 main:7 Coroutine chan int (A6)
-- build: E029 main:8 Actor spawn (A7)
-- build: E029 main:8 Actor cell (A7)
-- build: E028 main:9 Coroutine send (A6)
-- build: E028 main:10 Coroutine recv (A6)
-- build: E028 main:12 Coroutine close (A6)
-- build: E029 main:13 Actor endpoint (A7)
-- build: E028 main:13 Coroutine chan Msg (A6)
-- build: E028 main:14 Coroutine recv (A6)
-- build: E028 main:14 Coroutine send (A6)
-- build: E028 main:15 Coroutine select (A6)
-- build: E028 main:16 Coroutine send (A6)
-- build: E028 main:18 Coroutine go (A6)
-- build: E028 main:18 Coroutine task no value (A6)
-- build: E028 main:19 Coroutine await (A6)
-- build: E027 main:20 Growable map (A5)
-- build: E029 main:21 Actor decode (A7)
-- build: E029 main:23 Actor sendraw (A7)
-- The coroutine forms, typed and not analyzed (lang.md 4; suspension is
-- A6): go, await, spawn, channel, send, recv, close, select, for over a
-- channel, try on a bool and on an opt.
type Msg = enum Ping n int | Pong n int;
fn fetch name view byte -> arr byte = { let ch = channel arr byte; try recv ch; };
fn worker jobs chan int, results chan int = { for v in jobs { try send results (v * 10); }; };
fn main = {
  let a = go fetch "info_a";
  let b = go fetch "info_b";
  let x, y = await a, b;
  write x;
  write y;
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
  await t;
  let bytes = map (memcreate 4096);
  let decoded = decode Msg bytes;
  if decoded then print "a message\n";
  let sent = sendraw jobs bytes None;
  print picked " " sent "\n";
  exit 0;
};

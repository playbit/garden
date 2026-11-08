-- expect: ok
-- run: chan: 1 2 3
-- run: chan: drained, then None
-- run: chan: send with no receiver is false
-- run: chan: ok
-- Channels (lang.md 4): an unbuffered one, where each send waits for its
-- recv, read by for until the producer's wchan drops at its return; a
-- buffered one whose tx is dropped with values in it, drained in order and
-- then None; a send after the last rchan dropped is false.
fn producer out wchan int = { for i in 1..4 { try send out i; }; };
fn main = {
  let tx, rx = channel int;
  let p = go producer tx;
  print "chan:";
  for v in rx { print " " v; };
  print "\n";
  try await p;
  let btx, brx = channel int 2;
  try send btx 7;
  try send btx 8;
  drop btx;
  let x = try recv brx;
  let y = try recv brx;
  let z = recv brx;
  assert x == 7 && y == 8;
  if z then panic "chan: a value after the drain\n" else print "chan: drained, then None\n";
  let ctx, crx = channel int 1;
  drop crx;
  let ok = send ctx 9;
  if ok then panic "chan: sent with no receiver\n" else print "chan: send with no receiver is false\n";
  print "chan: ok\n";
  exit 0;
};

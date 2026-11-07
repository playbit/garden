-- expect: ok
-- run: chan: 1 2 3
-- run: chan: drained, then None
-- run: chan: send after close is false
-- run: chan: ok
-- Channels (lang.md 4): an unbuffered one, where each send waits for its
-- recv, read by for until it is closed; a buffered one closed with values
-- in it, drained in order and then None; send after close is false.
fn producer ch chan int = { for i in 1..4 { try send ch i; }; close ch; };
fn main = {
  let ch = channel int;
  let p = go producer ch;
  print "chan:";
  for v in ch { print " " v; };
  print "\n";
  try await p;
  let b = channel int 2;
  try send b 7;
  try send b 8;
  close b;
  let x = try recv b;
  let y = try recv b;
  let z = recv b;
  assert x == 7 && y == 8;
  if z then panic "chan: a value after the drain\n" else print "chan: drained, then None\n";
  let ok = send b 9;
  if ok then panic "chan: sent after close\n" else print "chan: send after close is false\n";
  print "chan: ok\n";
  exit 0;
};

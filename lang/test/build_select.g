-- expect: ok
-- run: select: default
-- run: select: recv 1
-- run: select: send
-- run: select: value 2
-- run: select: ok
-- select (lang.md 4): default when no case is ready; a park on a recv case
-- and a send case at once, completed by the feeder's send; the send case
-- completed by the feeder's recv; select as a value.
fn feeder a chan int, b chan int = { try send a 1; let v = try recv b; assert v == 10; };
fn main = {
  let a = channel int;
  let b = channel int;
  select { recv a v => panic "select: a value\n"; default => print "select: default\n"; };
  let f = go feeder a b;
  select { recv a v => print "select: recv " v "\n"; send b 10 => panic "select: sent\n"; };
  select { recv a v => panic "select: a value\n"; send b 10 => print "select: send\n"; };
  try await f;
  let c = channel int 1;
  try send c 2;
  let picked = select { recv c v => v; default => 0; };
  print "select: value " picked "\n";
  print "select: ok\n";
  exit 0;
};

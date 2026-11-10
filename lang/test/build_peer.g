-- expect: ok
-- suspends: fn main
-- The glang-peer shape of the boot channel (lang.md 2, "Two programs"): an
-- enum both ways on endpoint Reply, verified by its tag on every recv. It
-- cannot run without a peer: the test is the C it builds to.
type Reply = enum Ack n int | Nack;
fn main = {
  let tx, rx = endpoint Reply;
  try send tx (Ack { 1 });
  if let r = recv rx then match r { Ack n => print "ack " n "\n"; Nack => print "nack\n"; } else print "closed\n";
  exit 0;
};

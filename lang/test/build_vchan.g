-- expect: ok
-- suspends: fn shout need 3
-- suspends: fn upper need 3
-- suspends: fn main
-- run: vchan: hey!
-- run: vchan: one three
-- run: vchan: drained
-- run: vchan: ABC 2
-- run: vchan: ok
-- Any flat value over a channel (lang.md 4, A6b): an arr byte at a
-- rendezvous lands straight in the receiver's binding; two in a buffered
-- channel's byte queue, drained in order after the wchan dropped; a root
-- with a variable-size parameter, copied onto its own stacks at go, and a
-- variable-size result, copied into the awaiter's binding at await; a
-- variable-size local live across the await. The suspension report names
-- each root's stack need: its parameter, its buffer and the copy it sends or
-- returns, upper's as a root that never suspends.
fn shout name arr byte, out wchan arr byte = {
  var s = buffer byte;
  for b in name { push s b; };
  push s 33;
  try send out (copy s[0..s.len]);
};
fn upper name arr byte -> arr byte = { var s = buffer byte; for b in name { push s (b - 32); }; copy s[0..s.len]; };
fn main = {
  let tx, rx = channel arr byte;
  let t = go shout (copy "hey") tx;
  let got = try recv rx;
  print "vchan: " got "\n";
  try await t;
  let btx, brx = channel arr byte 2;
  try send btx (copy "one");
  try send btx (copy "three");
  drop btx;
  let a = try recv brx;
  let b = try recv brx;
  let c = recv brx;
  print "vchan: " a " " b "\n";
  if c then panic "vchan: a value after the drain\n" else print "vchan: drained\n";
  let u = go upper (copy "abc");
  var xs = buffer int;
  push xs 1;
  let r = try await u;
  push xs 2;
  print "vchan: " r " " xs.len "\n";
  print "vchan: ok\n";
  exit 0;
};

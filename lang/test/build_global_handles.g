-- expect: ok
-- run: call: 42 1
-- run: if: 2
-- run: cons: two, a name past fifteen
-- run: field: 6
-- run: element: 8
-- run: again: 4 made, a name past fifteen
-- run: main:16 index out of bounds
-- run: (a fault record)
-- A variable-size global holding handles, given a whole new value
-- (lang.md 2, "The order of evaluation"): the value is built aside and
-- copied in once the old handles drop, so a function the value calls
-- uses the old handles in place, which no rule sees through the call: a
-- call, a branch, a construction's slice field, a field of a global, an
-- element of one, and a callee that assigns the global itself; last an
-- element whose callee trims its buffer, checked after the callee ran.
-- Built in place after the drop, as before, the map of each read finds
-- its capability dropped and the callee that assigns drops one twice.
type HM = rec name str, m cap Memory;
type W = rec n int, h HM;
global gm HM;
global gw W;
global gb buffer HM;
global saw int;
fn byte0 h ref HM -> int = { if let v = map h.m then int v[0] else 99; };
fn fresh b int -> HM = {
  let h = HM { "made, a name past fifteen", try memcreate 4096 };
  if let v = map h.m then v[0] = byte b;
  h;
};
fn note -> HM = { saw = byte0 (ref gm); fresh 1; };
fn label -> str = if byte0 (ref gm) == 2 then "two, a name past fifteen" else "other, a long name";
fn mkw -> HM = fresh (byte0 (ref gw.h) + 1);
fn mkb -> HM = fresh (byte0 (ref gb[0]) + 1);
fn again -> HM = { gm = fresh 3; fresh (byte0 (ref gm) + 1); };
fn trimmed -> HM = { trim gb; fresh 9; };
fn main = {
  gm = fresh 42;
  gm = note ();
  print "call: " saw " " (byte0 (ref gm)) "\n";
  gm = if byte0 (ref gm) == 1 then fresh 2 else fresh 3;
  print "if: " (byte0 (ref gm)) "\n";
  gm = HM { label (), try memcreate 4096 };
  print "cons: " gm.name "\n";
  gw = W { 1, fresh 5 };
  gw.h = mkw ();
  print "field: " (byte0 (ref gw.h)) "\n";
  push gb (fresh 7);
  gb[0] = mkb ();
  print "element: " (byte0 (ref gb[0])) "\n";
  gm = again ();
  print "again: " (byte0 (ref gm)) " " gm.name "\n";
  gb[0] = trimmed ();
  exit 0;
};

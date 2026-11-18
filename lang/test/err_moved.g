-- expect: E027 bind:3 Moved tx moved at bind:2
-- expect: E027 pass:3 Moved tx moved at pass:2
-- expect: E027 sent:4 Moved tx moved at sent:3
-- expect: E027 store:3 Moved tx moved at store:2
-- expect: E027 started:3 Moved rx moved at started:2
-- expect: E027 dropped:3 Moved tx dropped at dropped:2
-- expect: E027 part:1 Moved h.h is part of h
-- expect: E027 narrowed:1 Moved h.o is part of h
-- expect: E027 glob:1 Moved g is a global
-- expect: E027 copied:1 Moved copy r holds a handle
-- expect: E027 each:1 Moved for over hs copies a handle
-- expect: E027 looped:2 Moved tx moved in a loop
-- expect: E027 branched:3 Moved tx moved at branched:2
-- expect: E027 indexed:3 Moved a moved at indexed:3
-- expect: E027 ranged:3 Moved a moved at ranged:3
-- expect: E027 nested:4 Moved a moved at nested:4
-- expect: E027 blocked:2 Moved tx moved in a block
-- expect: E027 blockdrop:2 Moved tx dropped in a block
-- expect: E027 blockres:2 Moved tx moved in a block
-- expect: E027 rebuildall:2 Moved h used in the value its assignment builds after dropping its old handles
-- expect: E027 rebuildif:2 Moved h used in the value its assignment builds after dropping its old handles
-- expect: E027 rebuildopt:2 Moved x used in the value its assignment builds after dropping its old handles
-- expect: E027 matched:6 Moved o moved at matched:5
-- expect: E027 somed:3 Moved tx moved at somed:2
-- expect: E027 somechoice:4 Moved tx moved at somechoice:3
-- Handles are single-owner (lang.md 4): a handle bound to another name,
-- passed to a function, sent, stored in a construction or given to go
-- moves, and the name it came from is dead; so is a dropped one. A handle
-- inside a value moves with the whole value: a field, a narrowed opt field
-- among them, a global and a copy are refused, as is for over elements
-- that hold one. A binding of a
-- loop's outside may not move inside the loop, nor one of a block's outside
-- inside the block, by a statement or as its result, since its callee may
-- call it again; the block's own bindings and parameters move, and the
-- outside's after the call. A move in one branch is a move after the if;
-- the other branch may still use the handle. An index is evaluated before
-- what it indexes, so a move in it is one before the buffer is read
-- (indexed), a range's bound too (ranged), and an index over a range
-- whose bound reads the buffer moved (nested). A variable-size place that
-- holds handles, a record holding a string or an element of one, has its
-- old handles dropped before its new value is built: a construction's
-- values are evaluated before the drop, so one takes a handle of the old
-- value along (rebuild, rebuildel), but a value that is no construction
-- of the place's type, an opt's too, may not use the place at all
-- (rebuildall, rebuildif, rebuildopt); taken into a
-- binding first, or out of a fixed-size record, a handle goes on too
-- (rebuildok, rebuildfix). A match on a choice of two
-- bindings takes the one that ran, and both are moved after (matched);
-- one on Some of a binding or of such a choice takes what it wraps (somed,
-- somechoice).
type Holder = rec h wchan int;
type Maybe = rec o opt wchan int;
fn take t wchan int;
fn sink r rchan int = { let v = recv r; };
global g opt wchan int = None;
fn bind = { let tx, rx = channel int; let t = tx; try send tx 1; };
fn pass = { let tx, rx = channel int; take tx; try send tx 1; };
fn sent = { let tx, rx = channel int; let otx, orx = channel wchan int; try send otx tx; try send tx 1; };
fn store = { let tx, rx = channel int; let r = Holder { tx }; try send tx 1; };
fn started = { let tx, rx = channel int; let t = go sink rx; let v = recv rx; };
fn dropped = { let tx, rx = channel int; drop tx; try send tx 1; };
fn part h Holder = { let t = h.h; };
fn narrowed h Maybe = if h.o then { let t = h.o; };
fn glob = { let t = g; };
fn copied r ref Holder = { let c = copy r; };
fn each hs buffer Holder = { for h in hs { try send h.h 1; }; };
fn looped = { let tx, rx = channel int; for i in 0..2 { let t = tx; }; };
fn branched c bool = { let tx, rx = channel int; if c then { let t = tx; } else { try send tx 1; }; try send tx 2; };
fn indexed = { var a = buffer Holder; var z = buffer Holder; try send a[{ z = a; 0; }].h 1; };
fn ranged = { var a = buffer Holder; var z = buffer Holder; try send a[{ z = a; 0; }..1][0].h 1; };
fn nested = { var a = buffer Holder; var b = buffer Holder; var z = buffer Holder; try send b[a.len - 1..1][{ z = a; 0; }].h 1; };
fn times n int, f (fn int -> bool) = { for i in 0..n { let k = f i; }; };
fn apply f (fn -> wchan int) -> wchan int = f ();
fn lend f (fn wchan int) = { let tx, rx = channel int; f tx; };
fn blocked = { let tx, rx = channel int; times 3 { i => let t = tx; true; }; };
fn blockdrop = { let tx, rx = channel int; times 3 { i => drop tx; true; }; };
fn blockres = { let tx, rx = channel int; let t = apply { tx; }; };
fn blockown = { let tx, rx = channel int; times 3 { i => let otx, orx = channel int; let t = otx; true; }; lend { h => let u = h; }; let t = tx; };
type HC = rec name str, c opt cap Memory;
type FC = rec n int, c opt cap Memory;
type QC = rec name str, tx opt wchan int;
fn keepall h HC -> HC = h;
fn rebuild = { var h = HC { "gamma", memcreate 4096 }; h = HC { "delta", h.c }; };
fn rebuildall = { var h = HC { "gamma", memcreate 4096 }; h = keepall h; };
fn rebuildel = { var qs = buffer QC; let w, r = channel int 1; push qs QC { "q", Some w }; qs[0] = QC { "x", qs[0].tx }; };
fn rebuildif c bool = { var h = HC { "gamma", memcreate 4096 }; h = if c then HC { "delta", h.c } else HC { "e", None }; };
fn rebuildok = { var h = HC { "gamma", memcreate 4096 }; let c = h.c; h = HC { "delta", c }; };
fn rebuildfix = { var f = FC { 1, memcreate 4096 }; f = FC { 2, f.c }; };
type HA = rec c opt cap Memory, name arr byte;
fn tailx s str -> arr byte = copy s[1..s.len];
fn takex x opt HA -> opt cap Memory = { if let v = x then { var g = v; let c = g.c; c; } else None; };
fn rebuildopt = { var x = Some HA { memcreate 4096, tailx "xa" }; x = HA { takex x, tailx "xb" }; };
fn matched c bool = {
  let tx, rx = channel int;
  let ty, ry = channel int;
  let o = Some tx;
  let q = Some ty;
  match (if c then o else q) { Some t => try send t 1; None => {}; };
  match o { Some t => try send t 2; None => {}; };
};
fn somed = {
  let tx, rx = channel int;
  match Some tx { Some t => try send t 1; None => {}; };
  try send tx 2;
};
fn somechoice c bool = {
  let tx, rx = channel int;
  let ty, ry = channel int;
  match Some (if c then tx else ty) { Some t => try send t 1; None => {}; };
  try send tx 2;
};

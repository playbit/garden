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
-- expect: E027 rebuildsize:1 Moved h used in the value its assignment builds after dropping its old handles
-- expect: E027 rebuildtail:2 Moved e used in the value its assignment builds after dropping its old handles
-- expect: E027 rebuildnest:2 Moved h used in the value its assignment builds after dropping its old handles
-- expect: E027 viewgone:4 Moved v moved at viewgone:3
-- expect: E027 rebuildloop:2 Moved h moved in a loop
-- expect: E027 matched:6 Moved o moved at matched:5
-- expect: E027 somed:3 Moved tx moved at somed:2
-- expect: E027 somechoice:4 Moved tx moved at somechoice:3
-- expect: E027 conditional:2 Moved tx moved at conditional:1
-- expect: E027 selected:1 Moved r moved at selected:1
-- expect: E027 skippedrestore:5 Moved tx dropped at skippedrestore:3
-- expect: E027 split:2 Moved port moved at split:1
-- expect: E022 droptext:3 Shrunk x under s
-- expect: E022 dropoption:3 Shrunk x under s
-- Handles are single-owner (lang.md 4): a handle bound to another name,
-- passed to a function, sent, stored in a construction or given to spawn coro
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
-- (rebuildall, rebuildif, rebuildopt), nor may a field built where it
-- stays (rebuildsize), though one that is copied there may (rebuildnext).
-- A move in a loop is told once, also when the assignment gives the name
-- a new value (rebuildloop). A variant of an enum is such a construction
-- (rebuildenum, rebuildtail). The value may not replace the binding either
-- (rebuildnest). A view goes with its owner, in the branch that takes it
-- (viewarm), and after the branches it is gone (viewgone). What was read out
-- of a dropped record may not be used after (droptext, dropoption), but
-- before the drop it may (dropread). A handle taken into a binding first, or
-- out of a fixed-size record, goes on too (rebuildok, rebuildfix). A match on a choice of two
-- bindings takes the one that ran, and both are moved after (matched);
-- one on Some of a binding or of such a choice takes what it wraps (somed,
-- somechoice).
type Holder = rec h wchan int
type Maybe = rec o opt wchan int
fn take t wchan int = { }
fn sink r rchan int = { let _ = recv r; }
global g opt wchan int = None
fn bind = { let tx, _ = channel int; let _ = tx; try send tx 1; }
fn pass = { let tx, _ = channel int; take tx; try send tx 1; }
fn sent = { let tx, _ = channel int; let otx, _ = channel wchan int; try send otx tx; try send tx 1; }
fn store = { let tx, _ = channel int; let _ = Holder { tx }; try send tx 1; }
fn started = { let _, rx = channel int; let _ = spawn coro sink rx; let _ = recv rx; }
fn dropped = { let tx, _ = channel int; drop tx; try send tx 1; }
fn part h Holder = { let _ = h.h; }
fn narrowed h Maybe = if h.o then { let _ = h.o; }
fn glob = { let _ = g; }
fn copied r ref Holder = { let _ = copy r; }
fn each hs buffer Holder = { for h in hs { try send h.h 1; }; }
fn looped = { let tx, _ = channel int; for _ in 0..2 { let _ = tx; }; }
fn branched c bool = { let tx, _ = channel int; if c then { let _ = tx; } else { try send tx 1; }; try send tx 2; }
fn indexed = { var a = buffer Holder; var z = buffer Holder; try send a[{ z = a; z.len; }].h 1; }
fn ranged = { var a = buffer Holder; var z = buffer Holder; try send a[{ z = a; z.len; }..1][0].h 1; }
fn nested = { var a = buffer Holder; var b = buffer Holder; var z = buffer Holder; try send b[a.len - 1..1][{ z = a; z.len; }].h 1; }
fn times n int, f (fn int -> bool) = { for i in 0..n { let _ = f i; }; }
fn apply f (fn -> wchan int) -> wchan int = f ()
fn lend f (fn wchan int) = { let tx, _ = channel int; f tx; }
fn blocked = { let tx, _ = channel int; times 3 { _ => let _ = tx; true; }; }
fn blockdrop = { let tx, _ = channel int; times 3 { _ => drop tx; true; }; }
fn blockres = { let tx, _ = channel int; let _ = apply { tx; }; }
fn blockown = { let tx, _ = channel int; times 3 { _ => let otx, _ = channel int; let _ = otx; true; }; lend { h => let _ = h; }; let _ = tx; }
type HC = rec name str, c opt cap Memory
type FC = rec n int, c opt cap Memory
type QC = rec name str, tx opt wchan int
fn keepall h HC -> HC = h
fn rebuild = { var h = HC { "gamma", memcreate 4096 }; h = HC { "delta", h.c }; }
fn rebuildall = { var h = HC { "gamma", memcreate 4096 }; h = keepall h; }
fn rebuildel = { var qs = buffer QC; let w, _ = channel int 1; push qs QC { "q", Some w }; qs[0] = QC { "x", qs[0].tx }; }
fn rebuildif c bool = { var h = HC { "gamma", memcreate 4096 }; h = if c then HC { "delta", h.c } else HC { "e", None }; }
fn rebuildok = { var h = HC { "gamma", memcreate 4096 }; let c = h.c; h = HC { "delta", c }; }
fn rebuildfix = { var f = FC { 1, memcreate 4096 }; f = FC { 2, f.c }; }
type HA = rec c opt cap Memory, name arr byte
fn tailx s str -> arr byte = copy s[1..s.len]
fn takex x opt HA -> opt cap Memory = { if let v = x then { var g = v; let c = g.c; c; } else None; }
fn rebuildopt = { var x = Some HA { memcreate 4096, tailx "xa" }; x = HA { takex x, tailx "xb" }; }
type NC = rec c opt cap Memory, name str, n int
type SC A = rec c opt cap Memory, n int, name A
fn keepfix f FC -> FC = f
fn sizex n int -> arr byte = if n == 0 then tailx "xa" else tailx "xab"
fn rebuildnext = { var h = NC { memcreate 4096, "x", 0 }; h = NC { h.c, (if h.n == 0 then "y" else "z"), h.n + 1 }; }
fn rebuildsize h ref SC (arr byte) = { h = SC { None, 1, sizex h.n }; }
type EC = enum Full c opt cap Memory, n int, name arr byte | Small n int
fn sizeof e ref EC -> int = match e { Full _ n _ => n; Small n => n; }
fn rebuildenum = { var e = Small { 1 }; e = Small { sizeof (ref e) + 1 }; assert sizeof (ref e) == 2; }
fn rebuildtail = { var e = Small { 1 }; e = Full { None, 1, sizex (sizeof (ref e)) }; assert sizeof (ref e) == 1; }
fn rebuildnest = { var h = HA { None, tailx "xa" }; h = { h = HA { None, tailx "xb" }; HA { None, tailx "xc" }; }; assert h.name.len == 1; }
type VC = rec m cap Memory, v view byte in m
fn keepview k VC -> int = k.v.len
fn viewarm -> int = {
  let m = try memcreate 4096
  let v = try map m
  if v.len > 4096 then keepview (VC { m, v }) else v.len
}
fn viewgone -> int = {
  let m = try memcreate 4096
  let v = try map m
  if v.len > 4096 then { let _ = keepview (VC { m, v }); }
  v.len
}
fn rebuildloop = { var h = FC { 1, None }; for i in 0..3 { if i > 0 then h = keepfix h; }; assert h.n > 0; }
fn matched c bool = {
  let tx, _ = channel int
  let ty, _ = channel int
  let o = Some tx
  let q = Some ty
  match (if c then o else q) { Some t => try send t 1; None => {}; }
  match o { Some t => try send t 2; None => {}; }
}
fn somed = {
  let tx, _ = channel int
  match Some tx { Some t => try send t 1; None => {}; }
  try send tx 2
}
fn somechoice c bool = {
  let tx, _ = channel int
  let ty, _ = channel int
  match Some (if c then tx else ty) { Some t => try send t 1; None => {}; }
  try send tx 2
}

fn conditional out opt wchan wchan int, tx wchan int = { select { send out tx _ => {}; default => {} }; drop tx }

fn selected rx rchan wchan int = {
  select { recv rx r => { let _ = try r; drop r } }
}

fn skippedrestore out opt wchan int = {
  var tx, _ = channel int 1
  let other, _ = channel int 1
  drop tx
  select {
    send out { tx = other; 0 } ok => try ok
    default => {}
  }
  try send tx 1
}
fn split port cap Mailbox = {
  let _, _ = std.mailbox.split int port
  drop port
}
type Titled = rec c opt wchan int, s str
fn droptext c wchan int = {
  let x = Titled { Some c, "text" }
  let s = x.s
  drop x
  print s "\n"
}
fn dropoption c wchan int -> int = {
  let x = Some (Titled { Some c, "text" })
  let s = (try x).s
  drop x
  s.len
}
fn dropread c wchan int = {
  let x = Titled { Some c, "text" }
  print x.s "\n"
  drop x
}

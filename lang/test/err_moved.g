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
-- Handles are single-owner (lang.md 4): a handle bound to another name,
-- passed to a function, sent, stored in a construction or given to go
-- moves, and the name it came from is dead; so is a dropped one. A handle
-- inside a value moves with the whole value: a field, a narrowed opt field
-- among them, a global and a copy are refused, as is for over elements
-- that hold one. A binding of a
-- loop's outside may not move inside the loop. A move in one branch is a
-- move after the if; the other branch may still use the handle.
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
fn each hs vec Holder = { for h in hs { try send h.h 1; }; };
fn looped = { let tx, rx = channel int; for i in 0..2 { let t = tx; }; };
fn branched c bool = { let tx, rx = channel int; if c then { let t = tx; } else { try send tx 1; }; try send tx 2; };

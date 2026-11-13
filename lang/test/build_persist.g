-- expect: ok
-- build: E030 doc:0 Persistent persist doc, whose type is not fixed-size (A8b)
-- build: E030 main:1 Persistent spawn worker reaches persist count, which a spawned cell's own table will hold (A8g)
-- build: E030 seed:0 Persistent global seed reads persist count in every cell, a spawned one too (A8g)
-- build: E030 start:0 Persistent global start reads persist count in every cell, a spawned one too (A8g)
-- What check accepts and build refuses until a later step (lang.md 5,
-- "Persistent roots"): a root whose type is not fixed-size (A8b); a spawn whose
-- function reaches a root, through what it calls, and in a program that
-- spawns, a global whose initializer reaches one, directly or through a
-- call, since every cell runs the initializers and a spawned cell's
-- roots would be its spawner's (A8g). A spawn that reaches none is built.
type Doc = rec items vec int;
persist doc Doc;
persist count int;
global seed int = count + 1;
global start int = first ();
fn first -> int = count;
fn bump = { count = count + 1; commit count; };
fn worker = { bump (); };
fn idle = { print "idle\n"; };
fn main = { let a = spawn worker; let b = spawn idle; push doc.items (seed + start); exit 0; };

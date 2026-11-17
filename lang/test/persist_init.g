-- expect: ok
-- A global whose initializer reads a root, through a call, is built in a
-- program that spawns: every cell runs the initializers, so every spawn of
-- the program names its cell, which reads its own table first, idle's
-- too, and a name given to it is its name (lang.md 4, "Actors").
persist count int;
global start int = first ();
fn first -> int = count + 1;
fn idle = { print "idle " start "\n"; };
fn main = { let c = try spawn idle "idler"; print "main " start "\n"; exit 0; };

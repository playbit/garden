-- expect: ok
-- A program with a root that spawns a function reaching none is built:
-- the program's own cell reads the root before main, a spawned cell reads
-- nothing (lang.md 3, "Persistent roots").
persist count int
fn idle = { print "idle\n" }
fn main = { count = count + 1; commit count; let _ = try spawn cell idle; exit 0 }

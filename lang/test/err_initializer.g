-- expect: E008 ga:1 Type expected a block for (fn T -> T)
-- expect: E007 gb:1 Unresolved nope (pending)
-- expect: E009 gc:1 Arity app takes 2 arguments, got 1
-- expect: E008 gd:1 Type expected a block for (fn T -> T)
-- A global's initializer is one statement of its own (lang.md 5): it is
-- checked whether or not the program reads the global, once, and its
-- reports name the global.
fn app x T, f (fn T -> T) -> T = f x
global ga int = app 1 it
global gb int = nope + true
global gc int = app nope
global gd int = app 1 2
fn main = { let _ = ga }

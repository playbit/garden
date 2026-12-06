-- expect: E010 a:1 Literal a spawn's name is 1 to 63 letters, digits, - and _, got ""
-- expect: E010 b:1 Literal a spawn's name is 1 to 63 letters, digits, - and _, got "a.b"
-- expect: E010 d:1 Literal a spawn's name is 1 to 63 letters, digits, - and _, got "a b"
-- expect: E010 e:1 Literal a spawn's name is 1 to 63 letters, digits, - and _, got "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijkl"
-- A spawn's name is a word (lang.md 4, "Actors"): 1 to 63 ASCII letters,
-- digits, - and _, so that it holds no "." and names nothing outside its
-- spawner's namespace.
persist count int
fn counter = { count = count + 1; commit count; }
fn a = { let c = try spawn cell counter ""; }
fn b = { let c = try spawn cell counter "a.b"; }
fn d = { let c = try spawn cell counter "a b"; }
fn e = { let c = try spawn cell counter "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijkl"; }

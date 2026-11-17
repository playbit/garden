-- expect: ok
-- build: E030 main:1 Persistent spawn worker names its cell, and the root namespace has no word for it: write spawn worker "name"
-- build: E030 main:2 Persistent spawn idle "x" names a cell that keeps no persistent root
-- What check accepts and build refuses about a spawn's name (lang.md 4,
-- "Actors"; lang.md 5): a spawn whose function reaches a root names its
-- cell, by the last word of the function's namespace, which a text's
-- root namespace has none of, or by a name given; a name given to a spawn
-- whose cell keeps no root is refused. A spawn that names its cell with a
-- name given is built, through what its function calls, and so is a root
-- whose type is not fixed-size, doc.
type Doc = rec items buffer int;
persist doc Doc;
persist count int;
fn first -> int = count;
fn bump = { count = count + 1; commit count; };
fn worker = { bump (); };
fn idle = { print "idle\n"; };
fn main = {
  let a = try spawn worker;
  let b = try spawn idle "x";
  let c = try spawn worker "fred-and_anne2";
  push doc.items (first () + 1);
  exit 0;
};

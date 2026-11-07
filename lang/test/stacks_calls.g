-- expect: ok
-- stacks: stacks 9
-- stacks: root doc 0
-- stacks: global log 1
-- stacks: fn fill 7..7 tmp=7
-- stacks: fn count none
-- stacks: fn fetch 7..7 tmp=7
-- stacks: fn twice 7..8 a=7 b=8
-- stacks: fn main 2..6 xs=2 ys=3 tmp=4 name=4 tmp=5 tmp=6
-- stacks: block main:6 none
-- stacks: fn each xs=vec int {main:6} 7..7 xs=7
-- build: E030 doc:0 Persistent persist doc (A8)
-- build: E027 log:0 Growable vec int (A5)
-- build: E027 main:1 Growable vec int (A5)
-- build: E027 main:2 Growable vec int (A5)
-- build: E027 main:2 Growable arr int (A5)
-- build: E027 main:3 Growable vec int (A5)
-- build: E027 main:3 Growable arr int (A5)
-- build: E027 main:4 Growable arr byte (A5)
-- build: E027 main:5 Growable arr byte (A5)
-- build: E027 main:6 Growable vec int (A5)
-- build: E027 each:1 Growable vec int (A5)
-- build: E027 main:7 Growable push (A5)
-- build: E027 fill:0 Growable arr int (A5)
-- build: E027 fill:0 Growable vec int (A5)
-- build: E027 fill:1 Growable push (A5)
-- build: E027 fill:2 Growable push (A5)
-- build: E027 fill:3 Growable vec int (A5)
-- build: E027 fill:3 Growable arr int (A5)
-- build: E027 fetch:0 Growable arr byte (A5)
-- build: E027 fetch:1 Growable arr byte (A5)
-- build: E027 twice:0 Growable arr byte (A5)
-- Stacks over the call graph (lang.md 3): a persistent root and a
-- variable-size global each take a stack of their own first; every
-- variable-size local, parameter copied in and temporary has a stack of
-- its own while it is live, assigned lowest-free in order and given back
-- at the end of its scope or statement; a callee's stacks begin above
-- everything its callers hold, so sibling callees share numbers; a
-- variable-size result is a temporary of the callee that the caller
-- copies into its own binding, and an argument that is a new value is a
-- temporary of the caller until the statement ends.
type Todo = rec done bool, text bound 64 byte;
type Doc = rec items vec Todo;
persist doc Doc 4;
global log vec int;
fn fill xs ref vec int -> arr int = { push xs 1; push log 2; copy xs[0..1]; };
fn count xs view int -> int = { var n = 0; for x in xs { n = n + 1; }; n; };
fn fetch name view byte -> arr byte = copy name;
fn twice a arr byte, b arr byte -> int = a.len + b.len;
fn each xs, f (fn int) = { for x in xs { f x; }; };
fn main = {
  var xs = vec int;
  let ys = fill xs;
  print (count xs) " " (count (fill xs)) "\n";
  let name = fetch "abc";
  print (twice (fetch name) (fetch "x")) "\n";
  each xs { print it "\n"; };
  push doc.items Todo { true, bound 64 byte };
  exit 0;
};

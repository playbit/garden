-- expect: ok
-- stacks: global log 0
-- stacks: fn fill 1 tmp=0
-- stacks: fn count none
-- stacks: fn fetch 1 tmp=0
-- stacks: fn twice none
-- stacks: fn main 5 xs=0 _=1 tmp=2 name=2 tmp=3 tmp=4 tmp=3
-- stacks: block main:6 none
-- stacks: fn each xs=buffer int {main:6} none
-- What each function holds at once (lang.md 5, "The stack report"): a
-- variable-size global has a stack of its own from the start, and a
-- persistent root none, since it is an object of its own in the high half
-- (lang.md 3, "Persistent roots"); every variable-size local and temporary
-- has one while it is live, given back at the end of its scope or
-- statement; a variable-size result is a temporary of the callee that the
-- caller copies into its own binding; and an argument stays where its
-- caller has it, a new value in a temporary until the statement ends, as
-- the copy of xs is for each, whose block could change xs.
type Todo = rec done bool, text buffer 64 byte
type Doc = rec items buffer Todo
persist doc Doc
global log buffer int
fn fill xs ref buffer int -> arr int = { push xs 1; push log 2; copy xs[0..1] }
fn count xs view int -> int = { var n = 0; for _ in xs { n = n + 1 }; n }
fn fetch name str -> arr byte = copy name
fn twice a arr byte, b arr byte -> int = a.len + b.len
fn each xs, f (fn int) = { for x in xs { f x } }
fn main = {
  var xs = buffer int
  let _ = fill xs
  print (count xs) " " (count (fill xs)) "\n"
  let name = fetch "abc"
  print (twice (fetch name) (fetch "x")) "\n"
  each xs { print it "\n" }
  push doc.items Todo { true, buffer 64 byte }
  exit 0
}

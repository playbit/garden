-- expect: E008 starter:1 Type expected prog rchan Msg, got prog0
-- expect: E008 starter:2 Type expected prog0, got prog rchan Msg
-- expect: E008 starter:3 Type prog takes a function, and Msg is a type
-- expect: E008 starter:4 Type prog takes a function, and LIMIT is a constant
-- expect: E008 starter:5 Type prog takes a function, and n is a local
-- expect: E008 starter:6 Type prog takes a function of the tree, and write is a builtin
-- expect: E008 starter:7 Type prog count: expected a program entry
-- expect: E011 starter:8 Generic prog none: a function with type variables or block parameters has no code hash
-- expect: E011 starter:9 Generic prog each: a function with type variables or block parameters has no code hash
-- A reader and a parameterless program have different interfaces.
type Msg = arr byte
const LIMIT int = 3
fn client input rchan Msg = { drop input; exit 0 }
fn silent = exit 0
fn want p prog rchan Msg = { }
fn bytes p prog0 = { }
fn count n int, other int = exit n
fn none -> opt T = None
fn each f (fn int) = f 1
fn starter n int = {
  want (prog silent)
  bytes (prog client)
  let a = prog Msg
  let b = prog LIMIT
  let c = prog n
  let d = prog write
  let e = prog count
  let f = prog none
  let g = prog each
}

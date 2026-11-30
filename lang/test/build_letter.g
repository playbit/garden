-- expect: ok
-- run: 3 4
-- A text's own type named by one letter, beside the prelude's declarations
-- of send, recv, encode and store, whose T is their type variable (lang.md
-- 2, "The ABI, generated"): a declaration reads the prelude alone, so this
-- T is not theirs, and the builtins take a value of it as of any type.
type T = rec x int
type U = rec y int
fn main = {
  let tx, rx = channel T 1
  assert send tx T { x = 3 }
  let bytes = encode U { y = 4 }
  if let v = recv rx then { if let u = decode U bytes then print v.x " " u.y "\n" }
  exit 0
}

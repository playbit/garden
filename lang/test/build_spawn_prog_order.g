-- expect: ok
-- build: E030 main:5 Persistent spawn prog aaa "e" names a cell that keeps no persistent root
-- build: E030 main:3 Persistent spawn prog aaa "c" names a cell that keeps no persistent root
-- Spawns of other programs are checked by program, in the order of their
-- definitions, up to the first with a wrong name.
fn aaa n int = print n
fn bbb n int = print n
fn main = {
  let c = try spawn prog bbb "b" 1
  drop c
  let d = try spawn prog aaa "c" 1
  drop d
  let e = try spawn prog aaa "e" 1
  drop e
}

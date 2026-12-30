-- expect: ok
-- An initializer that makes a private record gives each cell a name, as
-- one that reads a persistent root does (build_spawn_initializer).
global h int = recordstage 1
fn child n int = print n
fn main = {
  let d = try spawn cell child "x" 1
  drop d
  print h
}

-- expect: ok
-- build: E030 main:1 Persistent spawn cell child names its cell, and the root namespace has no word for it: write spawn cell child "name"
-- The same child started without a name: the root namespace has no word
-- to give it.
persist p int
global h int = p
fn child n int = print n
fn main = {
  let c = try spawn cell child 1
  drop c
  let d = try spawn cell child "x" 1
  drop d
  print h
}

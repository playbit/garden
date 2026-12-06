-- expect: ok
-- build: E030 main:2 Persistent spawn prog reader names its cell, and the root namespace has no word for it: write spawn prog reader "name"
-- A program spawn of a main that keeps a root names its cell (lang.md 4,
-- "Actors"), and the refusal says the spawn as written, spawn prog.
persist n int
fn reader = {
  let w, _ = endpoint int
  try send w n
}
fn main = {
  let w, _ = channel int
  let _ = try spawn prog reader w
}

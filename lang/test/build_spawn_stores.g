-- expect: ok
-- build: E030 blocks:1 Persistent x has an unused or repeated binding aa
-- build: E030 started:1 Persistent w needs bb
-- build: E030 plain:1 Persistent  has an unused or repeated binding aa
-- build: E030 launches:1 Persistent spawn cell launcher names its cell, and the root namespace has no word for it: write spawn cell launcher "name"
-- build: E030 long:1 Persistent z needs a_store_whose_name_has_more_than_32_characters
-- A block that nothing calls stores nothing (blocks). A coroutine runs in
-- the cell that starts it, and of two stores that a spawn lacks the first by
-- name is told (started). A cell that keeps nothing has no name (plain).
-- One that starts a program has a name, though it stores nothing (launches).
-- A message has the whole name of a store (long).
persist q int in cc
persist p int in aa
persist r int in bb
fn never f (fn) = {}
fn twice f (fn) = { f (); f () }
fn idle = { never { print p }; print r }
fn reads n int -> int = n + q
fn busy = {
  let t = spawn coro reads 1
  let _ = await t
  twice { print r }
}
fn nothing = { never { print p } }
fn blocks = { let _ = try spawn cell idle "x" in bb aa }
fn started = { let _ = try spawn cell busy "w" }
fn plain = { let _ = try spawn cell nothing in aa }
fn keeps = { print r }
fn launcher = { let _ = try spawn prog keeps "k" in bb }
fn launches = { let _ = try spawn cell launcher }
persist s int in a_store_whose_name_has_more_than_32_characters
fn longest = { print s }
fn long = { let _ = try spawn cell longest "z" }
fn main = {
  blocks ()
  started ()
  plain ()
  launches ()
  long ()
}

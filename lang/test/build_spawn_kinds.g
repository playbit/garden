-- expect: same
-- The three kind words after spawn (lang.md 4), each rendered as written:
-- a coroutine of this cell, a cell of this program at a function, and a
-- cell of another program, at a main named or a prog held.
persist n int in shared
fn twice x int -> int = x * 2
fn worker out wchan int = { try send out 1 }
fn reader = {
  let w, _ = endpoint int
  try send w n
}
fn launch p prog int, out wchan int -> opt cell = spawn prog p "held" out in shared
fn main = {
  let t = spawn coro twice 21
  print (try await t) "\n"
  let out, inbox = channel int
  let _ = try spawn cell worker out
  print (try recv inbox) "\n"
  let w, _ = channel int
  let _ = try spawn prog reader "named" w in shared
  let w2, _ = channel int
  let _ = try launch (prog reader) w2
}

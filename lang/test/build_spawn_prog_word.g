-- expect: ok
-- The prog after spawn is the kind word (lang.md 4), whatever else has the
-- name prog where it stands: a local, a parameter, a global or a function.
global prog int = 3
fn reader = {
  let w, _ = endpoint int
  try send w 1
}
fn local = {
  let prog = 1
  let w, _ = channel int
  let _ = try spawn prog reader w
  print prog "\n"
}
fn param prog int = {
  let w, _ = channel int
  let _ = try spawn prog reader w
  print prog "\n"
}
fn main = {
  local ()
  param 2
  let w, _ = channel int
  let _ = try spawn prog reader w
}

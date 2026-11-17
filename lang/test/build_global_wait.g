-- expect: ok
-- run: 7 0
-- A program that starts no coroutine runs nothing beside main while main
-- waits (lang.md 4, "Suspension points are words"), so it holds a
-- reference into a global that can shrink across a suspension point, a
-- recv here, and trims the global once the reference's scope is over.
type Item = rec id int, w float;
global xs buffer Item;
fn main = {
  push xs Item { 1, 0 };
  let tx, rx = channel int 1;
  try send tx 1;
  { let r = ref xs[0]; let x = try recv rx; r.id = 7; print r.id " "; };
  trim xs;
  print xs.len "\n";
};

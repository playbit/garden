-- expect: ok
-- run: 1500 true 250 5
-- run: 3 7 true 3 2
-- Points (lang.md 2, "Points"): a point is a place on a line and its span
-- a distance along it. Two points subtract into a span and compare, a span
-- added to a point or taken from it is a point, a literal beside a point
-- in a sum is of the span and one compared with it or wanted as it is the
-- point, and a point is read as its number where a number is wanted. A
-- constant folds through the rule. The prelude's MonoTime is a point of
-- Duration; Beat is this text's own, of its own Tick. point is a word
-- after a type's "=" alone, and a name everywhere else.
type Tick = int
const tick Tick = 1
type Beat = point Tick
const FIRST Beat = 0
const FOURTH Beat = FIRST + 3tick
const ORIGIN MonoTime = 0
fn after b Beat, n Tick -> Beat = b + n
fn between a Beat, b Beat -> Tick = b - a
fn due deadline MonoTime, now MonoTime -> bool = now >= deadline
fn sooner a MonoTime, c bool -> MonoTime = (1 + 2) + a - (if c then 2 else 3)
fn point x int -> int = x
fn asint n int -> int = n
fn lits c bool -> Beat = 5 - (if c then 1 else 2)
fn under c bool -> Beat = (if c then 6 else 7) - -(1 + 2)
fn rem -> Beat = 7 % 4
fn main = {
  let now = monotime ()
  let deadline = 1.5sec + now
  let left = deadline - now
  assert deadline != 0 && now >= ORIGIN && sooner now true - now == 1ns
  assert lits true == 4 && under true - FIRST == 9tick && FIRST > -(1 + 2)
  assert rem () - FIRST == 3tick
  print (left / 1ms) " " (due deadline (deadline + 1ns)) " " ((now + 250ms - now) / 1ms) " " ((now + 5 - now) / 1ns) "\n"
  let two = point 2
  let point = between FIRST FOURTH
  print (point / 1tick) " " ((after FOURTH 4tick - FIRST) / 1tick) " " (FOURTH > FIRST && FIRST == 0) " " (asint FOURTH) " " two "\n"
  exit 0
}

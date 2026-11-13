-- expect: ok
-- build: E008 main:2 Type frames Other: the frame events are Shown in this program
-- build: E025 main:3 Schema frames Held holds a handle, which sv's bytes cannot carry
-- build: E008 main:5 Type inputs Shown: the input events are Other in this program
-- What frames T and inputs T refuse when a program is built (lang.md 2):
-- a second type for the cell's events of a kind, and a type that holds a
-- handle. The two kinds have a type each.
type Shown = rec frame u64, when u64, period u64;
type Other = rec a u64, b u64, c u64;
type Held = rec m cap Memory, b u64, c u64;
fn main = {
  let a = frames Shown;
  let b = frames Other;
  let c = frames Held;
  let d = inputs Other;
  let e = inputs Shown;
  exit 0;
};

-- expect: ok
-- build: E008 main:2 Type frames Other: the frame events are Shown in this program
-- build: E025 main:3 Schema frames Held holds a handle, which sv's bytes cannot carry
-- What frames T refuses when a program is built (lang.md 2): a second
-- type for the cell's frame events, and a type that holds a handle.
type Shown = rec frame u64, when u64, period u64;
type Other = rec a u64, b u64, c u64;
type Held = rec m cap Memory, b u64, c u64;
fn main = {
  let a = frames Shown;
  let b = frames Other;
  let c = frames Held;
  exit 0;
};

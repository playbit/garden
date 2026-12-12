-- expect: ok
-- build: E008 main:2 Type std.display.frames Other: the frame events are Shown in this program
-- build: E025 main:3 Schema std.display.frames Held holds a handle, which Bedrock's bytes cannot carry
-- build: E008 main:5 Type std.input.events Shown: the input events are Other in this program
-- What std.display.frames T and std.input.events T refuse when a program is built (lang.md 2):
-- a second type for the cell's events of a kind, and a type that holds a
-- handle. The two kinds have a type each.
type Shown = rec frame u64, when u64, period u64
type Other = rec a u64, b u64, c u64
type Held = rec m cap Memory, b u64, c u64
fn main = {
  let _ = std.display.frames Shown
  let _ = std.display.frames Other
  let _ = std.display.frames Held
  let _ = std.input.events Other
  let _ = std.input.events Shown
  exit 0
}

-- expect: E013 taken:1 Discarded _ stands for Later, whose handle no arm takes: give it an arm
-- expect: E013 temp:1 Discarded _ stands for Later, whose handle no arm takes: give it an arm
-- expect: E013 fresh:1 Discarded _ stands for Full, whose handle no arm takes: give it an arm
-- expect: E013 freshopt:1 Discarded _ stands for Some, whose handle no arm takes: give it an arm
-- A match takes the value matched on every path when an arm binds a
-- handle or the value is no place, a call's result, and _ takes nothing:
-- a variant whose fields hold a handle, or Some of one, has an arm of its
-- own there (lang.md 4, "Handles"). A match that takes nothing may let _
-- stand for it (kept, keptopt).
type Held = enum Empty | Full c wchan int | Gone | Later c wchan int
fn make -> Held = Empty
fn maybe -> opt wchan int = None
fn taken h Held -> int = match h {
  Empty => 0
  Full c => {
    drop c
    1
  }
  _ => 2
}
fn temp -> int = match make () {
  Full c => {
    drop c
    1
  }
  _ => 2
}
fn fresh -> int = match make () {
  Empty => 0
  _ => 2
}
fn freshopt -> int = match maybe () {
  None => 0
  _ => 2
}
fn kept h Held -> int = match h {
  Empty => 0
  _ => 2
}
fn keptopt o opt wchan int -> int = match o {
  None => 0
  _ => 2
}

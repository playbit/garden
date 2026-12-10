-- expect: E013 taken:1 Discarded _ stands for Later, whose handle no arm takes: give it an arm
-- expect: E013 temp:1 Discarded _ stands for Later, whose handle no arm takes: give it an arm
-- An arm that binds a handle takes the value matched on every path, and
-- _ takes nothing: a variant whose fields hold a handle has an arm of its
-- own there (lang.md 4, "Handles"). A match that takes nothing may let _
-- stand for it (kept).
type Held = enum Empty | Full c wchan int | Gone | Later c wchan int
fn make -> Held = Empty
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
fn kept h Held -> int = match h {
  Empty => 0
  _ => 2
}

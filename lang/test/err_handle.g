-- expect: E008 f:2 Type clone takes a wchan, an rchan or a Memory capability, got task int; a task has one awaiter
-- expect: E008 g:2 Type clone takes a wchan, an rchan or a Memory capability, got cell
-- expect: E019 h:2 Place drop takes a binding that holds the handle
-- expect: E008 k:2 Type drop takes a handle, got int
-- The handle builtins' refusals (lang.md 4): clone takes a wchan, an rchan
-- or a Memory capability, since a task has one awaiter and a cell one
-- owner; drop takes a binding by name, and one that holds a handle.
fn one -> int = 1
fn idle = { }
fn f = { let t = spawn coro one; let u = clone t; }
fn g = { let c = try spawn cell idle; let d = clone c; }
fn h = { let tx, _ = channel int; drop (clone tx); }
fn k = { let n = 1; drop n; }

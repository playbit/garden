-- expect: E008 f:2 Type clone takes a wchan or rchan, got task int; a task has one awaiter
-- expect: E008 g:2 Type clone takes a wchan or rchan, got cap Memory
-- expect: E019 h:2 Place drop takes a binding that holds the handle
-- expect: E008 k:2 Type drop takes a handle, got int
-- The handle builtins' refusals (lang.md 4): clone takes a wchan or rchan, since
-- a task has one awaiter and a Memory capability's write right is
-- exclusive; drop takes a binding by name, and one that holds a handle.
fn one -> int = 1;
fn f = { let t = go one; let u = clone t; };
fn g = { let m = memcreate 4096; let c = clone m; };
fn h = { let tx, rx = channel int; drop (clone tx); };
fn k = { let n = 1; drop n; };

-- expect: E020 init:1 Flow a global's initializer suspends
-- A global's initializer runs before main, outside every coroutine, so it
-- may not suspend (lang.md 4, 5): reported by the coroutine pass on a
-- program the checker found clean.
fn one -> int = 1;
global init opt int = await (go one);

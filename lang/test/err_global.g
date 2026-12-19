-- expect: E020 init:1 Flow a global's initializer suspends
-- expect: E020 cell:1 Flow a global's initializer suspends
-- expect: E020 converted:1 Flow a global's initializer suspends
-- expect: E020 later:1 Flow a global's initializer calls get, which suspends
-- A global's initializer runs before main, outside every coroutine, so it
-- may not suspend (lang.md 4, 5): reported by the coroutine pass on a
-- program the checker found clean, for a suspension point of its own, a
-- call of a function that has one, and a spawn, whose spawner waits for
-- the cell's start; a spawn coro of such a function suspends nothing, nor does a
-- function that starts one.
fn one -> int = 1
fn get -> int = { let tx, rx = channel int 1; try send tx 3; try recv rx; }
fn idle = { }
global init opt int = await (spawn coro one)
global later int = { let _ = another; get () }
global another int = get ()
global cell int = { let _ = try spawn cell idle; 1; }
global task int = { let _ = spawn coro get; 1; }
fn start -> task int = spawn coro get
global bg task int = start ()
global converted int = int { yield (); 1 }

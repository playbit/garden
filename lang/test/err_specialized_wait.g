-- expect: E022 take:2 Shrunk gxs under r across a suspension point
type Item = rec id int, w float
global gxs buffer Item
global empty (fn)
fn take x T, f (fn) = { let r = ref gxs[0]; f (); r.w = 2; }
fn worker = yield ()
fn main = { let t = spawn coro worker (); take empty { yield () }; let _ = await t; }

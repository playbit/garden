-- expect: E020 init:1 Flow a global's initializer suspends
-- expect: E033 k:1 Suspension parameter name of g is arr byte, which no frame holds
-- expect: E033 k:2 Suspension the result of grow is vec int, which no frame holds
-- expect: E033 f:2 Suspension xs is live across recv
-- expect: E033 g:1 Suspension name is live across a call of f
-- expect: E033 h:1 Suspension a temporary is live across await
-- expect: E033 m:2 Suspension ys is live across send
-- No variable-size value lives across a suspension point (lang.md 3 and
-- 4): a local, a parameter copied in, a temporary of the statement, the
-- parameters and the result of a function go starts, the sized values
-- too, since every one of them is on a stack another frame may use in
-- between; and a global's initializer runs outside every coroutine.
global init opt int = recv (channel int);
fn f ch chan int -> int = { let xs = vec int; try recv ch; };
fn g name arr byte, ch chan int = { f ch; };
fn h t task int = { print (copy "abc"[0..3]) (try await t); };
fn grow -> vec int = { let v = vec int; v; };
fn k ch chan int = { let a = go g "x" ch; let b = go grow; };
fn each xs view int, body (fn int) = { for x in xs { body x; }; };
fn m ch chan int, xs view int = { let ys = vec int; each xs { try send ch it; }; };

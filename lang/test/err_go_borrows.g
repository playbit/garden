-- expect: E021 a:3 RootEscapes xs -> the coroutine
-- expect: E021 b:2 RootEscapes it -> the coroutine
-- expect: E021 c:3 RootEscapes xs -> the coroutine
-- expect: E021 d:2 RootEscapes m -> the coroutine
-- expect: E021 e:2 RootEscapes m -> the coroutine
-- expect: E021 f:1 RootEscapes m -> the coroutine
-- expect: E021 g:3 RootEscapes a block -> the coroutine
-- A coroutine borrows nothing (lang.md 4, "Structured"): its frame lasts
-- until it returns, and dropping its task only cancels it, so an
-- argument of spawn coro that holds a reference rooted in a binding, a parameter
-- or a temporary is E021: a ref (a), a task returned with a reference to
-- a local of the function that started it (b), a place given to a ref
-- parameter (c), a view mapped there (d), even when the handle is moved
-- after it (e) or is the function's result (f), and a block, which reads
-- the starter's frame (g). A coroutine is given what it reads as a value:
-- a copy (h), a clone of a handle (k) or a handle moved in with its view
-- in a record (m), each mapped where it is read.
type Item = rec id int, w float
type Mapped = rec mem cap Memory, bytes view byte in mem
fn readi r ref Item -> float = r.w
fn readv x view byte -> u32 = load u32 x 0
fn readc m cap Memory -> u32 = { let v = try map m; load u32 v 0; }
fn readm k Mapped -> u32 = load u32 k.bytes 0
fn copyi x Item -> float = x.w
fn run n int, f (fn int -> bool) -> int = { for i in 0..n { let _ = f i; }; n; }
fn keep m cap Memory -> Mapped = { let v = try map m; Mapped { m, v }; }
fn a = { var xs = buffer Item; push xs Item { 1, 0 }; let t = spawn coro readi (ref xs[0]); trim xs; let _ = await t; }
fn b -> task float = { var it = Item { 1, 0 }; spawn coro readi (ref it); }
fn c = { var xs = buffer Item; push xs Item { 1, 0 }; let t = spawn coro readi xs[0]; trim xs; let _ = await t; }
fn d = { let m = try memcreate 4096; let t = spawn coro readv (try map m); drop m; let _ = await t; }
fn e = { var m = try memcreate 4096; let t = spawn coro readv (try map m); m = try memcreate 4096; let _ = await t; }
fn f m cap Memory -> cap Memory = { let _ = spawn coro readv (try map m); m; }
fn g = { var xs = buffer Item; push xs Item { 1, 0 }; let t = spawn coro run 3 { _ => xs[0].w = 1; true; }; trim xs; let _ = await t; }
fn h = { var xs = buffer Item; push xs Item { 1, 0 }; let t = spawn coro copyi xs[0]; trim xs; let _ = await t; }
fn k = { let m = try memcreate 4096; let t = spawn coro readc (clone m); drop m; let _ = await t; }
fn m1 = { let t = spawn coro readm (keep (try memcreate 4096)); let _ = await t; }

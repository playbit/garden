-- expect: E021 f:4 RootEscapes o -> Mapped.bytes
-- expect: E021 g:2 RootEscapes v -> Mapped.bytes
-- expect: E021 h:3 RootEscapes m -> Mapped.bytes
-- expect: E027 k:4 Moved v moved at k:3
-- expect: E022 p:1 Shrunk r under v
-- expect: E027 q:5 Moved w moved at q:4
-- expect: E022 a1:3 Shrunk m under a reference into it held elsewhere
-- expect: E021 b1:3 RootEscapes m -> the coroutine
-- expect: E022 c1:3 Shrunk m under a reference into it held elsewhere
-- expect: E027 c2:3 Moved v moved at c2:3
-- expect: E022 x1:3 Shrunk m under a reference into it held elsewhere
-- expect: E022 g1:2 Shrunk p under v
-- expect: E022 g2:4 Shrunk r under v
-- An in field's view (lang.md 2, "Binding and references"): rooted in the
-- binding the construction moves into the handle's field, or E021: a
-- view of another handle, a view the function was given, a handle that
-- is no binding; the views rooted in the moved binding go with it into
-- the record, so a use of one after is E027, a slice of it too; and a
-- view read out of the record dies with the record's move. A view that
-- went elsewhere before, an argument of the call (a1), an earlier field
-- of an enclosing construction (c1) or another field of the record (x1),
-- is not taken along, so the move is E022, and one given to spawn coro is E021
-- at the spawn coro, since a coroutine borrows nothing (b1); after the move a use
-- is E027 (c2). A whole record written through a ref, a parameter's
-- or a binding's, drops the handle under a view read out of it (g1, g2).
-- keep, put,
-- update and wrap are fine: the record's view is its own, so the record is
-- returned and stored through a ref, and a view rooted elsewhere beside
-- it bounds it as any reference does.
type Mapped = rec mem cap Memory, bytes view byte in mem
type Caps = rec rings arr 2 opt Mapped, n int
type Mixed = rec mem cap Memory, bytes view byte in mem, name view byte
type Pair = rec b view byte, a Mapped
type Pair2 = rec a Mapped, b view byte
fn f = { let m = try memcreate 4096; let o = try memcreate 4096; let v = try map o; let _ = Mapped { m, v }; }
fn g v view byte -> Mapped = { let m = try memcreate 4096; Mapped { m, v }; }
fn h = { let m = try memcreate 4096; let v = try map m; let _ = Mapped { mem = try memcreate 4096, bytes = v }; }
fn k = { let m = try memcreate 4096; let v = try map m; let _ = Mapped { m, v }; store v 0 (u32 1); }
fn p c ref Caps = { if let r = c.rings[0] then { let v = r.bytes; c.rings[0] = Some r; store v 0 (u32 1); }; }
fn q c ref Caps = { let m = try memcreate 4096; let v = try map m; let w = v[0..8]; c.rings[0] = Some Mapped { bytes = v, mem = m }; store w 0 (u32 1); }
fn keep m cap Memory -> opt Mapped = if let v = map m then Some Mapped { mem = m, bytes = v } else None
fn put c ref Caps, k int, m cap Memory = { if let v = map m then c.rings[k] = Some Mapped { bytes = v, mem = m }; }
fn update c ref Caps, k int = { if let r = c.rings[k] then { store r.bytes 0 (u32 1); c.rings[k] = Some r; }; }
fn wrap m cap Memory, name view byte -> Mixed = { let v = try map m; Mixed { m, v, name }; }
fn mk -> Mapped = { let m = try memcreate 4096; let v = try map m; Mapped { m, v }; }
fn takes x view byte, r Mapped -> u32 = { drop r; load u32 x 0; }
fn reads x view byte -> int = int (load u32 x 0)
fn a1 = { let m = try memcreate 4096; let v = try map m; let _ = takes v (Mapped { m, v }); }
fn b1 = { let m = try memcreate 4096; let v = try map m; let t = spawn coro reads v; let r = Mapped { m, v }; drop r; let _ = await t; }
fn c1 = { let m = try memcreate 4096; let v = try map m; var p = Pair { b = v, a = Mapped { m, v } }; p.a = mk (); store p.b 0 (u32 1); }
fn c2 = { let m = try memcreate 4096; let v = try map m; var _ = Pair2 { a = Mapped { m, v }, b = v }; }
fn x1 = { let m = try memcreate 4096; let v = try map m; let _ = Mixed { m, v, v }; }
fn g1 p ref Mapped = { let v = p.bytes; p = mk (); store v 0 (u32 1); }
fn g2 = { var k = mk (); let r = ref k; let v = k.bytes; r = mk (); store v 0 (u32 1); }

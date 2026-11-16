-- expect: E008 NotView:0 Type n in mem: in follows a view, got int
-- expect: E008 NoField:0 Type bytes in mem names no cap Memory field before it
-- expect: E008 Later:0 Type bytes in mem names no cap Memory field before it
-- expect: E008 OptMem:0 Type bytes in mem names no cap Memory field before it
-- expect: E008 Chan:0 Type bytes in ch names no cap Memory field before it
-- expect: E008 Shape:0 Type bytes in mem: in is for a rec's field, not a variant's
-- expect: E014 a:1 Immutable Mapped.bytes is set where Mapped is made
-- expect: E014 b:1 Immutable Mapped.mem is set where Mapped is made
-- expect: E014 c:1 Immutable Mapped.bytes is set where Mapped is made
-- expect: E014 d:1 Immutable Mapped.mem is set where Mapped is made
-- An in field (lang.md 2, "Binding and references"): a view of a rec,
-- rooted in a cap Memory field before it, no opt; and the view and the
-- handle written by their record's construction alone, so that neither
-- an assignment, a ref nor a ref argument writes them. f is fine: an
-- element written through the view is the object's, not the record's.
type NotView = rec mem cap Memory, n int in mem;
type NoField = rec bytes view byte in mem;
type Later = rec bytes view byte in mem, mem cap Memory;
type OptMem = rec mem opt cap Memory, bytes view byte in mem;
type Chan = rec ch cap Channel, bytes view byte in ch;
type Shape = enum Box mem cap Memory, bytes view byte in mem | Dot;
type Mapped = rec mem cap Memory, bytes view byte in mem;
fn setm p ref cap Memory, m cap Memory = { p = m; };
fn a r ref Mapped, v view byte = { r.bytes = v; };
fn b r ref Mapped = { r.mem = try memcreate 4096; };
fn c r ref Mapped = { let x = ref r.bytes; };
fn d r ref Mapped = { setm r.mem (try memcreate 4096); };
fn f r ref Mapped = { r.bytes[0] = 1; store r.bytes 1 (u32 2); };

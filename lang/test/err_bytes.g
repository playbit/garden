-- expect: E008 f:1 Type load takes a number type, got Item
-- expect: E008 h:1 Type u32 takes a number, got bool
-- expect: E008 k:2 Type sendraw's gift is a Memory capability or a channel's sending handle, got cap Any
-- expect: E008 r:2 Type sendraw's gift is a Memory capability or a channel's sending handle, got rchan int
-- expect: E008 o:2 Type expected opt cap Any, got opt wchan int
-- expect: E008 unpack:1 Type packed needs an enum, got int
-- expect: E008 pipe:1 Type packed needs an enum, got Item
-- The checker's refusals over bytes (lang.md 2): load reads a number, a
-- record is decoded; a
-- conversion takes a number; sendraw's gift is a Memory capability, which
-- crosses as a READ clone, or a channel's sending handle, passed bare,
-- and never its receiving one.
type Item = rec id int
fn f b view byte = { let x = load Item b 0; }
fn h = { let n = u32 true; }
fn k ch cap Channel, c cap Any = { let b = try map (try memcreate 4096); let _ = sendraw ch b (Some c); }
fn r ch cap Channel, rx rchan int = { let b = try map (try memcreate 4096); let _ = sendraw ch b rx; }
fn o ch cap Channel, tx wchan int = { let b = try map (try memcreate 4096); let _ = sendraw ch b (Some tx); }
fn unpack bytes str = { let _ = decode packed int bytes }
fn pipe = { let _, _ = channel opt packed Item 1 }

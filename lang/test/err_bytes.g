-- expect: E008 f:1 Type load takes a number type, got Item
-- expect: E008 g:1 Type int of a float: trunc is the conversion
-- expect: E008 h:1 Type u32 takes a number, got bool
-- expect: E008 k:2 Type sendraw's gift needs a capability of a known kind, got cap Any
-- The checker's refusals over bytes (lang.md 2): load reads a number, a
-- record is decoded; a float becomes an integer through trunc alone; a
-- conversion takes a number; sendraw's gift crosses with the rights of its
-- kind, which a cap Any does not say.
type Item = rec id int;
fn f b view byte = { let x = load Item b 0; };
fn g x float = { let n = int x; };
fn h = { let n = u32 true; };
fn k ch cap Channel, c cap Any = { let b = map (memcreate 4096); let ok = sendraw ch b (Some c); };

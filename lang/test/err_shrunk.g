-- expect: E022 f:4 Shrunk xs under r
-- expect: E022 g:3 Shrunk xs under r
-- expect: E022 h:3 Shrunk m under bytes
-- expect: E022 m:3 Shrunk xs under r
-- A growable value shrunk under a live reference (lang.md 2): trim
-- invalidates references into the value, as a scope's exit does, so a
-- reference rooted in it may not be live at the trim; dropping a Memory
-- capability likewise under a view mapped through it; a growable var
-- given a whole new value is reset, so that is a shrink too. k is fine:
-- the reference's block ended before the trim.
type Item = rec id int, w float;
fn f = { var xs = vec Item; push xs Item { 1, 0 }; let r = ref xs[0]; trim xs; r.w = 2; };
fn g = { var xs = vec Item; let r = push xs Item { 1, 0 }; trim xs; };
fn h = { let m = memcreate 4096; let bytes = map m; drop m; };
fn k = { var xs = vec Item; { let r = push xs Item { 1, 0 }; r.w = 1; }; trim xs; };
fn m = { var xs = vec Item; let r = push xs Item { 1, 0 }; xs = vec Item; r.w = 2; };

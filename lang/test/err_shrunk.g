-- expect: E022 f:4 Shrunk xs under r
-- expect: E022 g:3 Shrunk xs under r
-- expect: E022 h:3 Shrunk m under bytes
-- expect: E022 m:3 Shrunk xs under r
-- expect: E022 p:3 Shrunk m under bytes
-- expect: E022 u:3 Shrunk m under bytes
-- expect: E022 w:3 Shrunk o under bytes
-- expect: E022 x:3 Shrunk b.m under bytes
-- A growable value shrunk under a live reference (lang.md 2): trim
-- invalidates references into the value, as a scope's exit does, so a
-- reference rooted in it may not be live at the trim; dropping a Memory
-- capability likewise under a view mapped through it, and moving one,
-- since its next holder may drop it, and sv unmaps it where it leaves the
-- cell; a growable var given a whole new value is reset, so that is a
-- shrink too, and so is a var holding a Memory capability given a new
-- one, whole, inside an opt or in a record's field (u, w, x), since the one it held is dropped
-- there. k is fine: the reference's block ended before the trim; q:
-- sendraw's gift goes as a clone, the giver's mapping kept; r: nothing is
-- rooted in a channel's handle, so its move is checked for nothing; and
-- s and t: a function's result leaves with every reference of the function
-- gone, alone or inside the value the function builds.
type Item = rec id int, w float;
fn f = { var xs = vec Item; push xs Item { 1, 0 }; let r = ref xs[0]; trim xs; r.w = 2; };
fn g = { var xs = vec Item; let r = push xs Item { 1, 0 }; trim xs; };
fn h = { let m = try memcreate 4096; let bytes = try map m; drop m; };
fn k = { var xs = vec Item; { let r = push xs Item { 1, 0 }; r.w = 1; }; trim xs; };
fn m = { var xs = vec Item; let r = push xs Item { 1, 0 }; xs = vec Item; r.w = 2; };
fn p tx wchan cap Memory = { let m = try memcreate 4096; let bytes = try map m; try send tx m; };
fn q ch cap Channel = { let m = try memcreate 4096; let bytes = try map m; try sendraw ch bytes (Some m); };
fn r tx wchan int, text view byte -> wchan int = { let v = text; let other = tx; other; };
fn s -> cap Memory = { let m = try memcreate 4096; let bytes = try map m; store bytes 0 1; m; };
type Both = rec m cap Memory, n int;
fn t -> Both = { let m = try memcreate 4096; let bytes = try map m; store bytes 0 1; Both { m, 1 }; };
fn u = { var m = try memcreate 4096; let bytes = try map m; m = try memcreate 8192; };
fn w = { var o = memcreate 4096; let bytes = try map (try o); o = memcreate 8192; };
fn x = { var b = Both { try memcreate 4096, 1 }; let bytes = try map b.m; b.m = try memcreate 8192; };

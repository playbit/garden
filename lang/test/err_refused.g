-- expect: E008 f:2 Type expected cap Memory, got opt cap Memory
-- expect: E008 g:3 Type cannot index opt view byte
-- expect: E013 h:1 Discarded opt cap Memory
-- expect: E013 k:2 Discarded opt view byte
-- expect: E013 p:1 Discarded opt cap Memory
-- expect: E013 q:1 Discarded opt cap Memory
-- expect: E013 r:1 Discarded opt cap Memory
-- memcreate and map are opt (lang.md 2, "The ABI, generated"): sv's
-- refusal is a value the program meets, so the result is no capability
-- and no view until try, if let or match has looked at it, and it cannot
-- be discarded, nor only tested when it holds a handle and lies nowhere:
-- a call's result (p), a field of one (q), an element of one (r). Nothing
-- would drop the capability; if let binds it.
fn f = { let m = memcreate 4096; let bytes = try map m; };
fn g = { let m = try memcreate 4096; let bytes = map m; bytes[0] = 1; };
fn h = { memcreate 4096; };
fn k = { let m = try memcreate 4096; map m; };
fn p = { if memcreate 4096 then print "room\n"; };
type Hold = rec o opt cap Memory, n int;
fn mk -> Hold = Hold { memcreate 4096, 1 };
fn mkfix -> arr 2 Hold = { var b = arr 2 Hold; b; };
fn q = { if (mk ()).o then print "room\n"; };
fn r = { assert (mkfix ())[0].o; };

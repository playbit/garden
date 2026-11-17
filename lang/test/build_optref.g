-- expect: ok
-- run: 3 0 true false 3 false false true false
-- An opt of a view is the view itself, its data pointer null for None
-- (lang.md 3): if let, match, try and a condition test that pointer. An
-- opt of a Memory capability is a type of its own beside sendraw's opt
-- cap Any, and goes where that is wanted as the same handle, which the
-- callee then drops. A condition may test one where it lies: a global, a
-- field of a parameter, a field through a reference a call returned.
fn size v opt view byte -> int = if let b = v then b.len else 0;
fn some v opt view byte -> bool = match v { Some b => true; None => false; };
fn must v opt view byte -> int = { let b = try v; b.len; };
fn held m opt cap Memory -> bool = if m then true else false;
fn any a opt cap Any -> bool = if a then true else false;
fn passed m opt cap Memory -> bool = any m;
global kept opt cap Memory;
fn tested -> bool = if kept then true else false;
type Hold = rec o opt cap Memory, n int;
fn first h ref Hold -> ref Hold = h;
fn through h ref Hold -> bool = if (first h).o then true else false;
fn param h Hold -> bool = if h.o then true else false;
fn all v view byte -> opt view byte = Some v;
fn main = {
  let text = copy "abc";
  print (size (all text)) " " (size None) " " (some (all text)) " " (some None) " ";
  print (must (all text)) " " (held None) " " (passed None) " " (passed (memcreate 4096));
  let t = tested ();
  print " " t "\n";
  exit 0;
};

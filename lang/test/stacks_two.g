-- expect: ok
-- stacks: stacks 3
-- stacks: fn main 0..2 a=0 b=1 d=2 c=2
-- build: E027 main:1 Growable vec int (A5)
-- build: E027 main:2 Growable vec int (A5)
-- build: E027 main:3 Growable push (A5)
-- build: E027 main:4 Growable push (A5)
-- build: E027 main:5 Growable vec int (A5)
-- build: E027 main:5 Growable push (A5)
-- build: E027 main:6 Growable vec int (A5)
-- build: E027 main:7 Growable push (A5)
-- build: E027 main:8 Growable vec int (A5)
-- Two growable locals live at once (lang.md 3): each is on top of a stack
-- of its own. Decision: a second stack, never a refusal; a scope's exit
-- frees it for the next local, so c takes the stack d's block gave back.
fn main = {
  var a = vec int;
  var b = vec int;
  push a 1;
  push b 2;
  { var d = vec int; push d 3; print d.len "\n"; };
  var c = vec int;
  push c 4;
  print a.len " " b.len " " c.len "\n";
  exit 0;
};

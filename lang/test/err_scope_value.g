-- expect: E021 a:1 RootEscapes z -> the block's value
-- expect: E021 b:1 RootEscapes xs -> the block's value
-- expect: E021 f:1 RootEscapes z -> the block's value
-- expect: E021 v:1 RootEscapes z -> the block's value
-- expect: E021 h:2 RootEscapes x -> the block's value
-- expect: E021 k:2 RootEscapes x -> the arm's value
-- A scope's value is not rooted in a binding the scope made, which the
-- scope's end drops (lang.md 2, "Binding and references"): a reference
-- into a fixed-size one points into a C local gone with the scope, a
-- block's (a), and a push's onto its own buffer 4 T (b); and a value
-- that holds references rooted in one may point into the scope, a record
-- of a reference to its local (f), of a view mapped from one (v), and one
-- bound in the scope whose reference was set to a later local (h). The
-- walk does not know where a bound value's references point, so it is
-- refused wherever they do, as a function's result is: an arm's that
-- unwraps a record of references (k). A value no one uses is none: the
-- same push as a block's last statement where the block is a statement,
-- an if's branch without else, a loop's body, the last statement of a
-- function with no result and of a block given to one whose block has
-- none, and a record of a reference to the local (w).
type Item = rec id int, w float;
type Both = rec m cap Memory, n int;
type RB = rec b ref Both;
type VB = rec v view byte;
fn app f (fn) = f ();
fn a = { let r = { var z = Both { try memcreate 4096, 1 }; ref z; }; r.n = 1; };
fn b = { let r = { var xs = buffer 4 Item; push xs Item { 1, 0 }; }; r.w = 2; };
fn f = { let r = { var z = Both { try memcreate 4096, 1 }; RB { ref z }; }; r.b.n = 1; };
fn v = {
  let r = { var z = Both { try memcreate 4096, 1 }; let m = try map z.m; VB { m }; };
  store r.v 0 (u32 1);
};
fn h = {
  var y = Both { try memcreate 4096, 1 };
  let r = { var x = RB { ref y }; var z = Both { try memcreate 4096, 1 }; x.b = ref z; x; };
  r.b.n = 1;
};
fn k o opt RB = {
  var y = Both { try memcreate 4096, 1 };
  let r = match o { Some x => x; None => RB { ref y }; };
  r.b.n = 1;
};
fn w c bool = {
  { var xs = buffer 4 Item; push xs Item { 1, 0 }; };
  if c then { var xs = buffer 4 Item; push xs Item { 2, 0 }; };
  for i in 0..2 { var xs = buffer 4 Item; push xs Item { i, 0 }; };
  { var z = Both { try memcreate 4096, 1 }; RB { ref z }; };
  app { { var xs = buffer 4 Item; push xs Item { 4, 0 }; }; };
  { var xs = buffer 4 Item; push xs Item { 3, 0 }; };
};
fn main = { };

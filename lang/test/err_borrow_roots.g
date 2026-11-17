-- expect: E021 local:2 RootEscapes a -> the result
-- expect: E021 view:2 RootEscapes a -> the result
-- expect: E021 last:2 RootEscapes a -> the result
-- expect: E021 branch:2 RootEscapes a -> the result
-- expect: E021 temp:1 RootEscapes a temporary -> the result
-- expect: E021 field:2 RootEscapes a -> the result
-- expect: E021 store:2 RootEscapes a -> kept.v
-- expect: E021 arm:2 RootEscapes a temporary -> name
-- expect: E022 arm:3 Shrunk x under name
-- expect: E021 two:2 RootEscapes a -> the result
-- expect: E021 twolast:2 RootEscapes a -> the result
-- expect: E021 own:1 RootEscapes b -> the block's result
-- expect: E021 inlet:1 RootEscapes a temporary -> s
-- expect: E021 inpair:1 RootEscapes a temporary -> s
-- expect: E021 inpair:1 RootEscapes a temporary -> n
-- expect: E021 inview:1 RootEscapes a temporary -> s
-- expect: E021 called:1 RootEscapes a temporary -> the result
-- expect: E021 iflet:1 RootEscapes a temporary -> s
-- expect: E021 matched:1 RootEscapes a temporary -> s
-- A value that goes where a reference is wanted is that reference, rooted
-- where the value lies (lang.md 2, "Binding and references"), as an
-- argument at a ref parameter is: an arr local returned as a str or a
-- view, by return or as the last value, or as a branch whose value is
-- one; a temporary arr returned so; an arr given to a view field of a
-- value that outlives it; either of two results, by return or as the
-- last value. One rooted in a ref parameter, static data or a global is
-- returned, an arr by value is copied out, and a block argument's return
-- is held to the block's floor, as its last value is: the function's
-- local outlives the call that runs the block, the block's own does not.
-- A block's, a branch's or an arm's value that lies in one of its own
-- bindings, an if let's and an arm's being copies of what they bind, is a
-- temporary of the statement, its stack held until the statement ends:
-- borrowed in it, at an argument, through a join, as a range or a slice
-- field, and refused past it, bound by a let, one or two, kept across a
-- whole new value of what it came from. One copied out is a value, an
-- element or a number read out of it too, and one of a binding outside
-- the block is that binding's. Two results of a call whose arr part is
-- returned as a str are a temporary.
type Text = enum Str s arr byte | Num n int;
type Note = rec n int, b str;
type V = rec v view byte;
global bytes arr 4 byte;
global kept V = V { v = bytes[0..1] };
fn local -> str = {
  let a = copy "past fifteen bytes, on a stack";
  return a;
};
fn view -> view byte = {
  var a = copy "a view of a local";
  return a;
};
fn last -> str = {
  let a = copy "the last value";
  a;
};
fn branch c bool -> str = {
  let a = copy "a branch";
  if c then a else "static";
};
fn temp -> str = copy "a temporary";
fn field -> V = {
  var a = copy "x";
  V { v = a };
};
fn store = {
  var a = copy "x";
  kept.v = a;
};
fn arm = {
  var x = Str { copy "abc" };
  let name = match x { Str s => s; Num n => "num"; };
  x = Num { 1 };
  print name "\n";
};
fn param p ref arr byte -> str = p;
fn whole -> str = bytes;
fn literal c bool -> str = if c then "a" else "b";
fn two x int -> str, int = {
  let a = copy "past fifteen bytes, on a stack of two";
  return a, x;
};
fn twolast x int -> str, int = {
  let a = copy "past fifteen bytes, on a stack of two";
  a, x;
};
fn twoparam p ref arr byte -> str, int = p, 1;
fn twovalue -> arr byte, int = {
  let a = copy "copied out";
  a, 1;
};
fn use f (fn -> str) -> int = {
  let s = f ();
  s.len;
};
fn outside -> int = {
  let a = copy "the function's local";
  use { return a; };
};
fn own -> int = use { let b = copy "the block's own"; return b; };
fn inlet c bool -> int = {
  let s = if c then { let a = copy "past fifteen bytes, in a block"; a; } else "lit";
  s.len;
};
fn inpair c bool -> int = {
  let s, n = if c then { let a = copy "past fifteen bytes, in a block"; a, 1; } else { "lit", 2; };
  s.len + n;
};
fn measure s str, z arr byte -> int = s.len + z.len;
fn inarg c bool -> int = measure (if c then { let a = copy "past fifteen bytes, in a block"; a; } else "lit") (copy "z");
fn inview -> int = {
  let s = { var a = copy "past fifteen bytes"; a[0..3]; };
  s.len;
};
fn copied -> int = {
  let x = { let a = copy "copied out of its block"; a; };
  x.len;
};
fn bypair c bool -> str, int = {
  let p, q = if c then { let a = copy "held by value"; a, 1; } else { copy "y", 2; };
  "lit", q + p.len;
};
fn pairs -> arr byte, int = {
  let a = copy "a call's own";
  a, 1;
};
fn called -> str, int = pairs ();
fn outer -> int = {
  let a = copy "the outer local, past fifteen";
  let s = if a.len > 3 then { let b = 1; a; } else "lit";
  s.len;
};
fn joined c bool -> int = measure (if c then copy "an outer value" else { let a = copy "the block's own, past fifteen"; a; }) (copy "z");
fn armed t Text -> int = measure (match t { Str x => copy "an outer value"; Num n => { let a = copy "the block's own, past fifteen"; a; }; }) (copy "z");
fn iflet o opt arr byte -> int = {
  let s = if let a = o then a else "lit";
  s.len;
};
fn matched t Text -> int = {
  let s = match t { Str x => x; Num n => "num"; };
  s.len;
};
fn copiedlet o opt arr byte -> int = {
  let x = if let a = o then a else copy "lit";
  x.len;
};
fn readarm t Text -> int = match t { Str x => x.len; Num n => n; };
fn sliced -> int = measure ({ let a = copy "past fifteen bytes, in a block"; a; }[0..20]) (copy "z");
fn slicedjoin c bool -> int = measure ((if c then { let a = copy "past fifteen, joined"; a; } else copy "x")[0..1]) (copy "z");
fn fielded -> int = measure { let r = Note { n = 1, b = "a field of the block's own, past fifteen" }; r; }.b (copy "z");
fn element -> int = {
  let x = { let a = copy "an element by value"; a; }[0];
  int x;
};
fn number -> int = { let r = Note { n = 7, b = "x" }; r; }.n;

-- expect: ok
-- stacks: stacks 7
-- stacks: fn items 5..5 b=5
-- stacks: fn show 5..6 o=5 g=6
-- stacks: fn user 5..6 tmp=6 tmp=5
-- stacks: fn named 5..5 u=5
-- stacks: fn main 0..4 t=1 tmp=0 t=2 u=3 a=0 b=1 t=3 tmp=2 t=2 tmp=3 x=4 w=2 tmp=4 p=3
-- run: some 100 2 0 1
-- run: two 2 1
-- run: holder a name longer than fifteen bytes 30
-- run: if let 2 1
-- run: parts abc 1
-- A new variable-size value that the emitted C writes where it goes
-- before or while its value is evaluated has its stack taken before the
-- value is walked (lang.md 3), so that no binding of a block inside the
-- value, whose stack the block's end gives back, lies there too: a Some
-- built where its temporary is, every binding of a let of two results,
-- each copied while the next is still read where the value left it, and
-- a call's result that holds slices, whose top is set before the
-- arguments run. An if let's value, and a let's of two results, is a
-- temporary until the statement ends, which the names are copies of.
type Item = rec id int, w float;
type Bag = rec extra int, items buffer Item;
type User = rec name str, age int;
fn items n int -> buffer Item = {
  var b = buffer Item;
  for i in 0..n { push b Item { i, 0 }; };
  b;
};
fn show o opt Bag = {
  match o {
    Some g => print "some " g.extra " " g.items.len " " g.items[0].id " " g.items[1].id "\n";
    None => print "none\n";
  };
};
fn user n int -> User = User { name = copy "a name longer than fifteen bytes", age = n };
fn named u User = { print "holder " u.name " " u.age "\n"; };
fn main = {
  let c = true;
  show (Some ({ var t = items 2; Bag { extra = 100, items = t }; }));
  let a, b = { var t = items 1; var u = items 2; u, t; };
  print "two " a.len " " b.len "\n";
  named (user (if c then { var t = items 3; t.len * 10; } else 0));
  if let x = { var t = items 2; Some t; } then { print "if let " x.len " " x[1].id "\n"; };
  let w = copy "abcdef";
  let p, q = { copy w[0..3], 1; };
  print "parts " p " " q "\n";
};

-- expect: ok
-- run: ada 3 a name longer than fifteen 26 ada@a-long-domain.example
-- run: borrowed ada and a name longer than fifteen
-- run: tags one 0 a tag longer than fifteen bytes
-- run: inner a short one an inner name past fifteen
-- run: users 3 Grace, a name past fifteen 85 g@x
-- run: copy 3 Grace, a name past fifteen g@x
-- run: after the copy changed, past fifteen bytes Grace, a name past fifteen
-- run: words 3 two a word past fifteen bytes 2
-- run: global kept in a global, long enough
-- run: trimmed 0 then a name past fifteen again
-- run: stored a new arr, past fifteen | made, past fifteen bytes | assigned, past fifteen bytes | an element, past fifteen
-- run: built a block's own, kept by its holder | through a call, past fifteen | a long literal, past fifteen bytes
-- Slices as fields (lang.md 3, "Slices"; docs/lang_plan.md A12): a
-- record, an arr n T and a buffer hold them, their elements of 15 bytes
-- or fewer in the slice's 16 and the longer ones behind the value, or in
-- the second part of a buffer's stack. An assignment writes the new
-- elements behind the old, which stay, so a borrow taken before reads
-- what it read; a copy, by a let, an argument, a result, a push or an
-- assignment, is the record and its live elements; trim empties a buffer
-- and its slices' part. A new arr stored where a slice is, pushed, made
-- into a field, assigned to one or to an element, is a temporary its
-- elements are copied from. A holder bound by a let, or made as a
-- temporary, is built where it goes while its value is evaluated, so its
-- stack is taken before a block inside the value takes one.
type User = rec name str, age int, email str;
type Inner = rec short str, long str;
type Outer = rec n int, inner Inner, tags arr 3 str;
global kept User;
fn make n str, a int, e str -> User = User { name = n, age = a, email = e };
fn named u ref User -> str = u.name;
fn add users ref buffer User, n str = { push users (make n 1 "x"); };
fn main = {
  var u = User { name = "ada", age = 36, email = "ada@a-long-domain.example" };
  let before = u.name;
  print u.name " " u.name.len;
  u.name = "a name longer than fifteen";
  print " " u.name " " u.name.len " " u.email "\n";
  print "borrowed " before " and " (named u) "\n";
  var o = Outer { n = 1, inner = Inner { "a short one", "an inner name past fifteen" } };
  o.tags[0] = "one";
  o.tags[2] = "a tag longer than fifteen bytes";
  let p = o;
  print "tags " p.tags[0] " " p.tags[1].len " " p.tags[2] "\n";
  print "inner " p.inner.short " " p.inner.long "\n";
  var users = buffer User;
  push users u;
  push users (make "Grace" 85 "g@x");
  add users "third";
  users[1].name = "Grace, a name past fifteen";
  print "users " users.len " " users[1].name " " users[1].age " " users[1].email "\n";
  let copied = users;
  users[1].email = "changed, past fifteen bytes";
  print "copy " copied.len " " copied[1].name " " copied[1].email "\n";
  print "after the copy " users[1].email " " copied[1].name "\n";
  var words = buffer str;
  push words "one";
  push words "two";
  push words "a word past fifteen bytes";
  let w = words;
  print "words " w.len " " w[1] " " w[2] " " (copy w[0])[1..3].len "\n";
  kept = make "kept in a global, long enough" 2 "k@x";
  print "global " kept.name "\n";
  trim users;
  print "trimmed " users.len " then ";
  push users (make "a name past fifteen again" 3 "y@x");
  print users[0].name "\n";
  var fresh = buffer str;
  push fresh (copy "a new arr, past fifteen");
  var m = User { name = copy "made, past fifteen bytes", age = 1, email = "" };
  var e = User { name = "", age = 2, email = "" };
  e.name = copy "assigned, past fifteen bytes";
  var tags = arr 2 str;
  tags[1] = copy "an element, past fifteen";
  print "stored " fresh[0] " | " m.name " | " e.name " | " tags[1] "\n";
  let held = { let a = copy "a block's own, kept by its holder"; User { name = a, age = 3, email = "" }; };
  let called = { let a = copy "through a call, past fifteen"; make a 4 ""; };
  let z = copy "ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ";
  print "built " held.name " | " called.name " | " (User { name = "a long literal, past fifteen bytes", age = { let a = copy "x"; a.len; }, email = "" }).name z[0..0] "\n";
};

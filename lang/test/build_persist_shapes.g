-- expect: ok
-- Persistent roots of every kind a schema has (lang.md 3, "A type that
-- changed"; lib/schema.h), whose C the emitter holds to the schema's
-- layout by a static assertion per type and field, so that this program
-- compiles only where the walk at a start lays a value out as C does:
-- every scalar, a prog, recs nested and empty, an enum whose variants
-- differ in size and alignment, an opt of a value and an opt link, arr and
-- buffer of records with a count, a type that reaches itself through a link, and the
-- object kinds, an arr, a buffer and a packed enum. A deprecated field is
-- read, copied and matched, and a record with one constructed by name.
type Empty = rec;
type Scalars = rec
  a int,
  b byte,
  c float,
  d bool,
  e i8,
  f i16,
  g i32,
  h u16,
  i u32,
  j u64,
  k f32;
type Shape = enum Dot | Small b byte | Wide w int, flag bool | Pair x i16, y f32;
type Node = rec v int, next opt link Node, back opt link Node;
type Inner = rec x byte, y i32;
type Outer = rec tag byte, inner Inner, after byte, maybe opt Inner, none Empty;
type User = rec
  name buffer 16 byte,
  age int deprecated,
  born int,
  email buffer 8 byte;
type All = rec
  s Scalars,
  shape Shape,
  nodes buffer 4 Node,
  head opt link Node,
  outer arr 3 Outer,
  user User,
  hash prog arr byte;
type Doc = rec id int, users buffer User;
persist all All;
persist doc Doc;
persist bytes arr byte;
persist shape packed Shape;
fn main = {
  let a = all.user.age;
  let u = all.user;
  var v = User { name = all.user.name, born = all.user.born + a };
  v = u;
  all.user = v;
  match all.shape { Dot => print "dot\n"; Small b => print b "\n"; Wide w flag => print w "\n"; Pair x y => print x "\n"; };
  push doc.users User { born = 1 };
  commit all doc bytes shape;
};

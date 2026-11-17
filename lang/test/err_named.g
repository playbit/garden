-- expect: E008 Ptr:0 Type a named type is no second name for the rec Point
-- expect: E008 Kind:0 Type a named type is no second name for the enum Shape
-- expect: E008 Again:0 Type a named type is no second name for the named type Msg
-- expect: E025 Loop:0 Schema Loop contains itself
-- expect: E025 Odd:0 Schema Odd contains itself
-- expect: E008 main:2 Type expected wchan arr byte, got wchan Msg
-- expect: E011 main:3 Generic T is arr byte and wchan Msg
-- expect: E008 note:1 Type expected Note, got Msg
-- expect: E008 all:1 Type expected buffer arr byte, got buffer Msg
-- expect: E008 make:1 Type Msg is a named type, which has no fields
-- expect: E008 more:1 Type expected Count, got int
-- expect: E010 big:1 Literal 300 does not fit Small
-- Named types (lang.md 2, "Definitions") that are refused. A named type is
-- not a second name for a rec, an enum or a named type, and one that holds
-- itself with no rec between has no layout; a rec between is fine, as
-- Next and Node are. A value fits across the name at the top and only
-- there: a wchan Msg is no wchan arr byte, a variable bound to arr byte by
-- a value is not a wchan Msg's, two named types of one structure are two
-- types, and so are a buffer of each. A named type has no fields, and a
-- named number is not added to another number, nor is a literal it cannot
-- hold.
type Msg = arr byte;
type Note = arr byte;
type Point = rec x int, y int;
type Shape = enum Dot | Box w int;
type Ptr = Point;
type Kind = Shape;
type Again = Msg;
type Loop = buffer Loop;
type Odd = opt Even;
type Even = arr 2 Odd;
type Next = opt link Node;
type Node = rec next Next, v int;
type Count = int;
type Small = byte;
fn bytes out wchan arr byte -> bool = send out (encode Point { 1, 2 });
fn put v T, ch wchan T -> bool = send ch v;
fn main = {
  let out, inbox = endpoint Msg;
  try bytes (clone out);
  try put (encode Point { 3, 4 }) out;
};
fn note m Msg -> Note = m;
fn all xs buffer Msg -> buffer arr byte = xs;
fn make -> Msg = Msg { };
fn more c Count, n int -> Count = c + n;
fn big -> Small = 300;

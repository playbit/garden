-- expect: E010 LONG:1 Literal field name holds at most 8 bytes, got 12
-- expect: E010 LONGER:1 Literal field name holds at most 8 bytes, got 12
-- expect: E010 ESCAPE:1 Literal field name holds an unknown escape
-- expect: E010 CALLED:1 Literal field name is a string literal or a string constant
-- expect: E008 FIX:1 Type a constant of Fixed: field xs is arr 2 int, which waits for a constant that needs one
-- expect: E008 NEST:1 Type a constant of Nest: field inner is Card, which waits for a constant that needs one
-- expect: E008 WIDE:1 Type a constant of Wide: field words is buffer 4 int, which waits for a constant that needs one
-- expect: E010 CALL:1 Literal a constant is literals, constants and operators
-- expect: E010 GLOB:1 Literal count is not a constant
-- expect: E010 OVER:1 Literal overflow in i8
-- expect: E008 NOPROG:1 Type expected prog arr byte, got int
-- expect: E015 BARE:1 Escape worker is a function, not a value
-- expect: E010 HELD:1 Literal field main is a prog f
-- expect: E010 COPY:1 Literal a constant of a rec is a construction of it
-- expect: E008 OTHER:1 Type expected Card, got Pad
-- What a constant of a rec may not be (docs/source.md 11; lang.md 5): a
-- string longer than its count, as a literal or a string constant; an
-- escape that is none; a string that is no literal; a field that is no
-- scalar, buffer n byte or prog T, here an arr 2 int, a rec and a buffer
-- 4 int; a
-- scalar that is no constant, a call or a global, or overflows its type; a
-- prog field given what is no prog, a function by its bare name, or a
-- prog that is no prog f; a value that is no construction, or one of
-- another rec.
type Card = rec name buffer 8 byte, n i8, main prog arr byte;
type Pad = rec b byte;
type Fixed = rec n int, xs arr 2 int;
type Nest = rec inner Card;
type Wide = rec words buffer 4 int;
fn worker = exit 0;
global count i8 = 3;
global given prog arr byte;
fn mk -> arr byte = "x";
const TOOLONG arr byte = "far too long";
const GOOD Card = Card { name = "good", n = 1, main = prog worker };
const LONG Card = Card { name = "far too long" };
const LONGER Card = Card { name = TOOLONG };
const ESCAPE Card = Card { name = "a\qb" };
const CALLED Card = Card { name = mk () };
const FIX Fixed = Fixed { n = 1 };
const NEST Nest = Nest { };
const WIDE Wide = Wide { };
const CALL Card = Card { n = i8 (clock ()) };
const GLOB Card = Card { n = count };
const OVER Card = Card { n = 100 + 100 };
const NOPROG Card = Card { main = 3 };
const BARE Card = Card { main = worker };
const HELD Card = Card { main = given };
const COPY Card = GOOD;
const OTHER Card = Pad { b = 1 };

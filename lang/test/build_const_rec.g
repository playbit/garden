-- expect: ok
-- run: 16 56 104
-- Constants of a rec (docs/source.md 11, an app): each field a scalar, a
-- buffer n byte or a prog T, the value a construction, named or positional,
-- its scalars folded from literals, constants and operators, its bounds
-- strings of at most n bytes, a literal or a string constant, its progs
-- prog f, and the fields it leaves out zero. No program reads one yet
-- (build_const_rec_later.g). A rec of such fields is laid out by the front
-- end (lang/layout.c), and the static assertions where its struct is
-- declared hold that layout to the C compiler's, which this program's C
-- compiles: Pad's padding after a byte, Mixed's after a buffer and none
-- before a prog, Every's of every kind.
type Msg = arr byte;
type Card = rec name buffer 8 byte, about buffer 32 byte, n int, main prog Msg;
type Pad = rec b byte, n int;
type Mixed = rec s buffer 3 byte, n u32, p prog arr byte;
type Every = rec i int, b byte, f float, t bool, a i8, c i16, d i32, e u16, g u32, h u64, k f32, s buffer 5 byte, p prog arr byte;
const LIMIT int = 4;
const NAME arr byte = "card";
fn client = { let out, inbox = endpoint Msg; exit 0; };
const CARD Card = Card { name = "abc", about = "what it is", n = LIMIT * 2, main = prog client };
const PLACED Card = Card { NAME, "", 3, prog client };
const EMPTY Card = Card { };
const EVERY Every = Every { i = -2, b = 255, f = 1.5, t = true, a = -1, c = -300, d = 70000, e = 65535, g = 4000000000, h = 18446744073709551615, k = 0.1, s = "a\n\0", p = prog main };
fn main = {
  let p = Pad { b = 1, n = 2 };
  let m = Mixed { n = 7 };
  let e = Every { i = 1 };
  print (encode p).len " " (encode m).len " " (encode e).len "\n";
  exit 0;
};

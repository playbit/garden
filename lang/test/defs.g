-- fmt: same
-- Definitions (lang.md 2, "Definitions"): type, fn, global, persist, const, raw fn.
type Item = rec id int, w float;
type Todo = rec done bool, text buffer 64 byte;
type Shape = enum Circle r float | Rect w float, h float | Dot;
type Unit = rec;
type Big = rec
  a int,
  b byte,
  c float,
  d bool;
type Widths = rec
  a i8,
  b i16,
  c i32,
  d u16,
  e u32,
  f u64,
  g f32;
type Every = rec
  a arr 4 int,
  b arr byte,
  c buffer 64 byte,
  d buffer Item,
  e view byte,
  f ref Item,
  g link Node,
  h opt link Node,
  i packed Shape,
  j cap Channel,
  k wchan int,
  l rchan int,
  m task arr byte,
  n cell;
fn mul a int, b int -> int = a * b;
fn send ch cap Channel, msg view byte, gift opt cap Any;
fn clock -> int;
fn divmod a int, b int -> int, int = a / b, a % b;
fn each xs, n int;
fn filter xs view T, keep (fn T -> bool) -> buffer T;
fn apply f (fn), g (fn -> int), h (fn int, int -> int, int);
fn main = { exit 0; };
raw fn flush = asm "dsb ishst";
global count int = 0;
global table arr 512 u64 align 4096 section ".bss.pgtable";
global zero int;
persist doc Doc;
const KIND_PRESENT u32 = 3;
const NEG int = -SIZE / 2;
const SIZE int = 4 * 1024;

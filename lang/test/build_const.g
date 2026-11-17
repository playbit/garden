-- expect: ok
-- run: 4096 -3 3 255 16 true 3.5 -40 3 1 6 hello
-- run: present
-- Named constants (lang.md 2, "Definitions"; docs/lang_plan.md A6d): folded
-- at compile time from literals, other constants and the operators, in the
-- constant's type; a count in arr, buffer and channel; a string constant;
-- a constant where a value of its type is expected, in a comparison and a
-- construction.
const KIND_PRESENT u32 = 3;
const SIZE int = 4 * 1024;
const NEG int = 1 - SIZE / 1024;
const POS int = -NEG;
const MAX_BYTE byte = 0xFF;
const MASK u16 = 0x0F;
const HALF float = 7 / 2;
const OFF i32 = -40;
const BIG u64 = 18446744073709551615;
const FLAG bool = SIZE > 100 && !(NEG == 0) && BIG > 1;
const COUNT int = 3;
const PREFIX arr byte = "hello";
type Grid = rec cells arr COUNT int, kind u32;
fn main = {
  var g = Grid { kind = KIND_PRESENT };
  for i in 0..COUNT { g.cells[i] = i + 1; };
  var b = buffer COUNT byte;
  push b MAX_BYTE;
  let tx, rx = channel int COUNT;
  for i in 0..COUNT { try send tx (i * 2); };
  var sum = 0;
  for i in 0..COUNT { sum = sum + try recv rx; };
  print SIZE " " NEG " " POS " " MAX_BYTE " " (MASK + 1) " " FLAG " " HALF " " OFF " " g.cells[COUNT - 1] " " b.len " " sum " " PREFIX "\n";
  if g.kind == KIND_PRESENT then print "present\n" else print "absent\n";
  exit 0;
};

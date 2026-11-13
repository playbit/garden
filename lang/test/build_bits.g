-- expect: ok
-- run: 18 52 86 255 4279383126 true false 2 16 8 32769 4278190080 0
-- The bit operators (lang.md 2, "Expressions and statements") on the
-- unsigned types: a colour taken apart and put together, a flag tested
-- without parentheses, a byte's bit shifted out of its width, and
-- constants folded.
const ALPHA u32 = 0xFF << 24;
const FLAGS u16 = 0x8000 | 1;
const NONE byte = 0xF0 >> 4 ^ 0x0F;
const CLIP u32 = 2;
fn channel c u32, k u32 -> u32 = c >> k * 8 & 0xFF;
fn pack a u32, r u32, g u32, b u32 -> u32 = a << 24 | r << 16 | g << 8 | b;
fn main = {
  let c = pack 0xFF 0x12 0x34 0x56;
  let f = u32 6;
  let b = byte 0x81;
  print (channel c 2) " " (channel c 1) " " (channel c 0) " " (channel c 3) " " c " ";
  print (f & CLIP != 0) " " (f & 1 != 0) " " (b << 1) " " (b >> 3) " " (f ^ 14) " ";
  print FLAGS " " ALPHA " " NONE "\n";
  exit 0;
};

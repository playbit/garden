-- expect: ok
-- run: producer: sending
-- run: main: got 7 from the producer
-- run: print: -5 0 9223372036854775807 -128 -32768 -2147483648 ref 7
-- run: print: 255 65535 4294967295 1234567890123 true false
-- run: print: 1.5 -0.25 3.0 0.5 10000000000000 nan big
-- run: print: str view hello bytes
-- run: long: 0123456789 (the ten digits 420 times, 4,200 bytes, then the newline: 4,207 bytes in two WRITEs of 4,096 and 111)
-- run: print: ok
-- run: print: end
-- run: sv: cell 0: exit 0: exits=14 wall=<ms> ms
-- print builds one buffer and writes it once (lang.md 2 and 4;
-- docs/lang_plan.md A6e): every printer's type, an int through a ref, a
-- string literal, a string constant, a view and an arr; a print whose
-- argument suspends, which writes nothing until the argument is in, so
-- the producer's line lands before it, whole; a line longer than the page,
-- written in two pieces; and two prints of literals alone in a row, two
-- writes of one literal each, pushed with one doorbell. Every other print
-- is one WRITE: sv counts 14 exits, the nine doorbells of the writes, the
-- EXIT and the four of every cell's start, STARTED the last (an empty
-- main costs 5); the same program cost 80 when print wrote each argument.
const HELLO arr byte = "hello";
global long arr 4200 byte;
fn producer tx wchan int = {
  print "producer: sending\n";
  try send tx 7;
};
fn ints a int, b i8, c i16, d i32, r ref int = {
  print "print: " a " " 0 " " 9223372036854775807 " " b " " c " " d " ref " r "\n";
};
fn main = {
  let tx, rx = channel int;
  let p = go producer tx;
  print "main: got " (try recv rx) " from the producer\n";
  try await p;
  var x = 7;
  ints (-5) (i8 (-128)) (i16 (-32768)) (i32 (-2147483648)) x;
  print "print: " (byte 255) " " (u16 65535) " " (u32 4294967295) " " (u64 1234567890123) " " true " " false "\n";
  let zero = 0.0;
  let huge = 3000000000000.0 * 3000000000.0;
  print "print: " 1.5 " " (-0.25) " " 3.0 " " (f32 0.5) " " 10000000000000.0 " " (zero / zero) " " huge "\n";
  let s = "view bytes";
  print "print: " "str" " " s[0..4] " " HELLO " " s[5..10] "\n";
  for k in 0..4200 { long[k] = byte (48 + k % 10); };
  print "long: " long[0..4200] "\n";
  print "print: " "ok" "\n";
  print "print: " "end\n";
  exit 0;
};

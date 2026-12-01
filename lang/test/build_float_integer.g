-- expect: ok
-- run: float-to-integer conversions passed
-- Check both float widths against all eight integer destinations.
fn all x T = {
  assert byte x == 42 && i8 x == 42 && i16 x == 42 && i32 x == 42
  assert int x == 42 && u16 x == 42 && u32 x == 42 && u64 x == 42
}
fn missing -> T = { panic "unreachable" }
fn main = {
  all 42.75
  all (f32 42.75)
  assert byte 255.75 == 255 && byte (-0.75) == 0
  assert i8 (-128.75) == -128 && i8 127.75 == 127
  assert i16 (-32768.75) == -32768 && u16 65535.75 == 65535
  assert i32 (-2147483648.75) == -2147483648 && u32 4294967295.75 == 4294967295
  assert u64 18446744073709549568.0 == 18446744073709549568
  assert u64 (f32 9223372036854775808.0) == 9223372036854775808
  assert u64 18446744073709551615 == 18446744073709551615
  assert u32 (if false then missing () else 1 << 31) == 2147483648
  print "float-to-integer conversions passed\n"
}

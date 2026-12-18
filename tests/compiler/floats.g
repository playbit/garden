-- run: nan big -big 0.0 0.0
-- run: -3.5 1.75 0.5 10000000000000
-- run: separate true true
-- run: 16777216 16777220 9007199254740992
-- NaNs are unordered. Reciprocals distinguish +0 from -0.
fn special z float = {
  let nan = z / z
  let inf = 1.0 / z
  assert nan != nan && !(nan == nan) && !(nan < z) && !(nan <= z)
  assert !(nan > z) && !(nan >= z) && !(z < nan) && !(z >= nan)
  assert inf > z && -inf < z && 1.0 / -z == -inf
  assert -z == z && 1.0 / -(-z) == inf
  print nan " " inf " " (-inf) " " z " " (-z) "\n"
}

-- The low-order term survives a fused multiply-add. Both precisions
-- must instead round the product before subtracting one.
fn separate x float -> bool = (1.0 + x) * (1.0 - x) - 1.0 == 0.0
fn single x f32 -> bool = (1.0 + x) * (1.0 - x) - 1.0 == 0.0

fn round a int, b u64 = {
  print (int (f32 a)) " " (int (f32 (a + 2))) " " (u64 (float b)) "\n"
}

fn main = {
  assert -(-2.5) == 2.5 && 1.0 / -(-(-0.0)) < 0.0
  special 0.0
  fields 0.0
  narrow (f32 0.0)
  bounds (-9223372036854775808.0) 18446744073709549568
  print (-3.5) " " (7.0 / 4.0) " " (f32 0.5) " " 10000000000000.0 "\n"
  print "separate " (separate (1.0 / 134217728.0)) " " (single (1.0 / 8388608.0)) "\n"
  round 16777217 9007199254740993
  exit 0
}

fn narrow z f32 = {
  let nan = z / z
  let inf = 1.0 / z
  assert nan != nan && !(nan < z) && !(nan <= z)
  assert !(nan > z) && !(nan >= z) && inf > z
  assert 1.0 / -z == -inf && -z == z
  assert int (f32 (-3.75)) == -3 && u32 (f32 (-0.75)) == 0
  assert f32 (float (f32 2.75)) == 2.75
}

fn bounds x float, y u64 = {
  assert int x == -9223372036854775808
  assert float (int x) == x
  assert u64 (float y) == y
  assert byte (-0.999) == 0 && i8 (-128.999) == -128
  assert u64 (f32 9223372036854775808.0) == 9223372036854775808
}

-- A signed zero and a NaN retain their bits through differently aligned
-- fields, an array write, a branch and passing a record by value.
type Sample = rec x f32, y float
fn read a Sample, first bool -> float = if first then float a.x else a.y
fn fields zero float = {
  var samples = arr 2 Sample
  samples[1] = Sample { f32 (-zero), zero / zero }
  let neg = read samples[1] true
  let nan = read samples[1] false
  assert 1.0 / neg < 0.0 && nan != nan
}

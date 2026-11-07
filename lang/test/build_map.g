-- expect: ok
-- run: 4096 7 7 42
-- map (lang.md 2, "The ABI, generated"): a Memory object mapped as a view
-- of its bytes, written and read back, and mapped again through the same
-- handle, which reads what the first mapping wrote.
fn main = {
  let m = memcreate 4096;
  let bytes = map m;
  for i in 0..bytes.len { bytes[i] = 7; };
  bytes[4095] = 42;
  let again = map m;
  print bytes.len " " bytes[0] " " again[100] " " again[4095] "\n";
  exit 0;
};

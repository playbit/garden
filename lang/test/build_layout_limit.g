-- expect: ok
-- build: E004 main:2 Limit arr 2000000000 int has a layout larger than 4294967295 bytes
-- A type of more than 4 GiB is named, not the definition that uses it.
fn d2 -> opt task arr 3 arr 2000000000 int = None
fn main = {
  let b = d2 ()
  if let _ = b then print 1
}

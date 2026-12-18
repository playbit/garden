-- run: abc -17 250 true 1.25!
fn second -> i16 = {
  printbyte 99
  -17
}

fn main = {
  printbyte 97
  printbytes "b"
  let src = byte 250
  print " " (second ()) " " src " " true " " 1.25 "!\n"
  assert printlen == 0
}

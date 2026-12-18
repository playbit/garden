-- Hash all pixels including transparent padding, at the full atlas resolution.
fn main = {
  let a = std.ui.icons.asset ()
  var hex = buffer 64 byte
  let digits = "0123456789abcdef"
  for b in a.desc.hash {
    push hex digits[int (b >> 4)]
    push hex digits[int (b & 15)]
  }
  print "atlas " hex[0..64] "\n"
}

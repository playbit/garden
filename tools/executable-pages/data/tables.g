-- Check the readers even without the optional Japanese face installed.
fn main = {
  use std.text.unicode std.text.latin std.text.cjk
  let mem = try memcreate (24 * 1024 * 1024)
  let out = try map mem
  var pos = 0
  var marks = buffer latin.Mark
  for i in 0..0x110000 {
    let cp = u32 i
    store out pos (unicode.properties cp)
    store out (pos + 4) (u32 (unicode.cjkscript cp))
    let first = marks.len
    cjk.decompose cp marks
    store out (pos + 8) (u32 (marks.len - first))
    pos = pos + 12
    var composed = marks[first].cp
    for j in first..marks.len {
      let part = marks[j].cp
      store out pos part
      pos = pos + 4
      if j > first then composed = cjk.compose composed part
    }
    store out pos composed
    pos = pos + 4
  }
  var hex = buffer 64 byte
  let digits = "0123456789abcdef"
  for b in sha256 out[0..pos] {
    push hex digits[int (b >> 4)]
    push hex digits[int (b & 15)]
  }
  print "tables " hex[0..64] "\n"
}

-- Print each checked, unpadded record for the host to concatenate.

fn main = {
  var pos = 0
  while pos < DATA.len {
    let p = prepare (ref pos) scratch
    let size = p.end * 4
    assert std.outline.valid scratch[0..(size + 1023) / 1024 * 1024]
    var header = arr 20 byte
    store header 0 (u32 size)
    store header 4 p.bounds
    print "record "
    hex header
    print "\n"
    var i = 0
    while i < size {
      let end = if i + 64 < size then i + 64 else size
      print "words "
      hex scratch[i..end]
      print "\n"
      i = end
    }
  }
  assert pos == DATA.len
}

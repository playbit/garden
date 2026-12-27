-- run: record: 1 7 5, 2 7 1
type Keys = rec names int, bytes buffer byte
global keys Keys

-- A global keeps its own storage when it takes a new record, so a later
-- function's buffer does not write over it.
fn clear = {
  keys = Keys { names = keys.names + 1 }
  push keys.bytes 7
}

fn other -> int = {
  var b = buffer byte
  for _ in 0..5 { push b 9 }
  b.len
}

fn main = {
  clear ()
  let n = other ()
  print "record: " keys.bytes.len " " (int keys.bytes[0]) " " n ", "
  clear ()
  let _ = other ()
  print keys.names " " (int keys.bytes[0]) " " keys.bytes.len "\n"
}

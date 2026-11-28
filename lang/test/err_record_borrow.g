-- expect: E022 readbad:4 Shrunk xs under a reference into it held elsewhere
-- expect: E022 hashbad:3 Shrunk xs under a reference into it held elsewhere
fn clear xs ref buffer byte -> int = { trim xs; 0 }
fn readbad -> int = {
  var xs = buffer byte
  push xs 0
  var dst = arr 1 byte
  recordread xs[0..1] (clear xs) dst
}
fn hashbad -> int = {
  var xs = buffer byte
  push xs 0
  let n, digest = recordhash xs[0..1] (clear xs) 0
  n
}

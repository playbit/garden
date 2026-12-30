-- expect: ok
-- only: main
-- New arrays whose elements could hold references hold none yet. A choice
-- between them, or a block that gives one, borrows nothing.
type Named = rec n int, name opt view byte
global kept arr 2 Named

fn made k int -> arr 2 Named = if k == 0 then (arr 2 Named) else { (arr 2 Named) }

fn main = {
  let k = kept.len
  let first = if k == 2 then (arr 2 Named) else (arr 2 Named)
  var second = match k { 0 => first; _ => (arr 2 Named) }
  second = { if k == 2 then (made k) else (arr 2 Named) }
  kept = if k == 2 then kept else (arr 2 Named)
  print (first.len + second.len)
}

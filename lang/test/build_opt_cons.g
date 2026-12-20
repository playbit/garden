-- expect: ok
-- run: 1 5 7 9 4 7 8 none 2 0
-- run: named 4
-- A construction of T where an opt T is wanted is Some of it (lang.md 2,
-- "Types"), built in place in the option's payload: assigned to a field,
-- to an element, to a local, through a ref and through a reference
-- parameter, a variant into an opt of its enum, and pushed onto a buffer
-- of options, a record that holds a str too.
type TapMark = rec x int, y int
type Shape = enum Dot | Circle r int | Rect w int, h int
type Holder = rec m opt TapMark, a arr 2 opt TapMark, s opt Shape
type Named = rec name str, n int

fn set o ref opt TapMark, x int = {
  o = TapMark { x, 2 }
}

fn mk x int -> opt TapMark = TapMark { x, 0 }

fn xof o opt TapMark -> int = if let m = o then m.x else -1

fn missing -> opt int = None

fn nested p opt opt ref int, v opt opt view byte = {
  assert p
  assert p
  assert copy p == 12
  p = 7
  assert v
  assert v
  assert v.len == 2
}

fn replace p opt opt ref cap Memory = {
  assert p
  assert p
  p = try memcreate 4096
}

-- A missing option contributes no second root to the result.
fn choose first bool, a opt view int, b opt view int -> opt view int = {
  if first then return a
  b
}

fn relay first bool, x opt view int, unused opt view int -> opt view int = {
  if first then return choose true x None
  choose false None x
}

fn forward first bool, x view int -> opt view int = {
  var local = arr 2 int
  relay first x local
}

fn main = {
  var values = arr 2 int
  values[0] = 42
  assert (try forward true values)[0] == 42
  assert (try forward false values)[0] == 42
  var memory = try memcreate 4096
  replace memory
  let v = try map memory
  store v 0 (u32 1)
  -- Some adds a tag even when the payload already has one.
  let both = Some (Some 17)
  assert both
  assert both
  assert both == 17
  let outer = Some (missing ())
  if let _ = try outer then panic "inner option was present"
  var n = 12
  let pointer = Some (ref n)
  let wrapped = Some pointer
  if let inner = wrapped then assert copy (try inner) == 12 else panic "missing outer tag"
  if wrapped then { assert wrapped; assert copy wrapped == 12 }
  var bytes = arr 2 byte
  let ids = try map int memory
  ids[0] = 12
  nested ids[0] bytes
  assert ids[0] == 7
  nested n bytes
  assert n == 7
  var h = Holder { }
  h.m = TapMark { 1, 2 }
  h.a[1] = TapMark { 5, 6 }
  set (ref h.a[0]) 7
  print (xof h.m) " " (xof h.a[1]) " " (xof h.a[0])
  var o = mk 3
  o = TapMark { 9, 9 }
  let hr = ref h
  hr.m = TapMark { 4, 4 }
  print " " (xof o) " " (xof h.m)
  h.s = Rect { 3, 4 }
  if let s = h.s then {
    match s {
      Rect w hh => print " " (w + hh)
      Circle _ => print " circle"
      Dot => print " dot"
    }
  }
  var b = buffer opt TapMark
  push b TapMark { 8, 1 }
  push b None
  print " " (xof b[0]) " " (if let _ = b[1] then "some" else "none")
  b[1] = TapMark { x = 2 }
  if let m = b[1] then print " " m.x " " m.y "\n"
  var ns = buffer opt Named
  push ns Named { "named", 4 }
  if let m = ns[0] then print m.name " " m.n "\n"
  exit 0
}

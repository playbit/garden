-- run: before 255 -8 4294967295 -300 -70000 true
-- run: left 255 -128 4294967295 -300 -70000 true
-- run: right 255 -8 4294967295 -32768 -70000 true
-- run: after 255 -8 4294967295 -300 -70000 true
-- Narrow members bracket padding before and after the nested record.
type Inner = rec x i8, y u32, z i16
type Outer = rec tag byte, item Inner, count i32, on bool

fn change a Outer, left bool -> Outer = {
  var b = a
  if left then b.item.x = -128 else b.item.z = -32768
  b
}

fn report label str, a Outer = {
  print label " " a.tag " " a.item.x " " a.item.y " " a.item.z " " a.count " " a.on "\n"
}

fn main = {
  let a = Outer { 255, Inner { -8, 4294967295, -300 }, -70000, true }
  let b = change a true
  let c = change a false
  report "before" a
  report "left" b
  report "right" c
  report "after" a
  exit 0
}

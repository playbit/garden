-- run: packet: first second
-- Reuse the callee's result slot for a None, then a different Some.
fn packet text str -> int, opt arr byte = {
  if text.len == 0 then return 0, None
  text.len, Some (copy text)
}

fn main = {
  let a, first = packet "first"
  let b, empty = packet ""
  let c, second = packet "second"
  assert a == 5 && b == 0 && c == 6
  if let _ = empty then panic "unexpected bytes"
  if let x = first then {
    if let y = second then {
      print "packet: " x " " y "\n"
      return
    }
  }
  panic "missing bytes"
}

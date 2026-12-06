-- expect: E020 waits:0 Flow scrub fn requires ordinary calls and native stack storage
-- expect: E020 grows:0 Flow scrub fn requires ordinary calls and native stack storage
-- expect: E008 owned:0 Type scrub fn parameters must be refs, views or slices
-- expect: E020 starts:0 Flow scrub fn requires ordinary calls and native stack storage
-- expect: E020 started:0 Flow scrub fn requires ordinary calls and native stack storage
fn waiting -> bool = { yield (); true; }
fn growing dst view byte -> bool = {
  var scratch = buffer byte
  push scratch 9
  dst[0] = scratch[0]
  true
}

scrub fn waits dst view byte -> bool = waiting ()
scrub fn grows dst view byte -> bool = growing dst
scrub fn owned bytes arr 32 byte -> bool = bytes[0] != 0
fn running = { let _ = 0; }
scrub fn starts bytes str -> bool = { let _ = spawn coro running (); true; }
scrub fn started bytes str -> bool = bytes.len > 0
fn main = {
  var bytes = arr 32 byte
  assert waits bytes
  assert grows bytes
  assert owned bytes
  assert starts bytes
  let _ = spawn coro started "test"
}

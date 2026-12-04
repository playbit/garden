-- expect: E022 joined:4 Shrunk out under t
-- expect: E022 called:4 Shrunk out under t
-- expect: E021 usep:4 RootEscapes it -> h.r
-- A slice that may be static data or a slice of one binding is bounded by
-- that binding alone (lang.md 2, "Binding and references"): static data
-- neither ends nor shrinks, and nothing is written into it through a
-- slice. So a shrink of another binding under such a slice is no shrink
-- of its storage, whether the slice comes from an if in place, either arm
-- first, or from a function that returns either, as one value or one of
-- two results, and a shrink of the binding it may be a slice of still is.
-- Only a value that is all slices: static data is also raw memory, which a
-- ref beside a slice in two results writes.
fn either bytes str, pos int -> str = if pos >= bytes.len then "" else bytes[pos..bytes.len]
fn two bytes str, pos int -> str, int = {
  if pos >= bytes.len then return "", 0
  return bytes[pos..bytes.len], 1
}
fn apart = {
  var out = buffer byte
  let tx = copy "hello"
  let t = either tx 0
  let u, n = two tx 1
  let w = if tx.len > 9 then "" else tx[0..1]
  let v = if tx.len > 9 then tx else ""
  push out 1
  trim out
  print t u n w v "\n"
}
fn joined = {
  var out = buffer byte
  push out 104
  let t = if out.len > 3 then "" else out[0..1]
  trim out
  print t "\n"
}
fn called = {
  var out = buffer byte
  push out 104
  let t = either out 0
  trim out
  print t "\n"
}
type Item = rec n int
type H = rec r ref Item
fn pair x str -> ref H, str = {
  return ref (at 0x1000 H), x
}
fn usep = {
  var it = Item { 1 }
  let buf = copy "abcdefghijklmnopqrstuvwxyz"
  let h, s = pair buf
  h.r = ref it
  print s
}

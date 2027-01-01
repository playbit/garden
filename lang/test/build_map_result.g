-- expect: ok
-- A function's result keeps what is mapped from a handle in it, so a view
-- that went into a part of the result may still be read (lang.md 4).
type Mapped = rec mem cap Memory, bytes view byte in mem
type Sized = rec part Mapped, len int
fn sized -> Sized = {
  let mem = try memcreate 4096
  let v = try map mem
  Sized { part = Mapped { mem = mem, bytes = v }, len = v.len }
}
fn main = {
  let s = sized ()
  assert s.part.bytes.len == s.len
}

-- expect: same
-- run: 7 32
-- run: none
-- run: 0
-- run: 171 205
-- prog f and prog T (docs/source.md 8, 11). client takes rchan Msg,
-- so prog client is a prog rchan Msg. silent takes no arguments and
-- prog silent is a prog0, distinct from a binary digest to the
-- checker. starter holds both program values. A prog T value is
-- the 32 bytes of a code hash: one comes out of bytes by decode, which is
-- None unless they are 32, crosses in a rec, and is zero where a
-- construction leaves it out.
type Msg = arr byte
type Entry = rec n int, main prog rchan Msg
const IMAGE str = "ab000000000000000000000000000000000000000000000000000000000000cd"
fn client input rchan Msg = {
  drop input
  exit 0
}
fn silent = exit 0
fn want p prog rchan Msg = { }
fn bytes p prog0 = { }
fn starter = {
  want (prog client)
  bytes (prog silent)
}
fn main = {
  let h = sha256 "client"
  if let p = decode prog rchan Msg h then {
    let a = Entry { n = 7, main = p }
    let b = try decode Entry (encode a)
    print b.n " " (encode b.main).len "\n"
  }
  if let _ = decode prog0 "short" then print "some\n" else print "none\n"
  let z = Entry { n = 0 }
  print (encode z.main)[31] "\n"
  let image = encode (binary IMAGE)
  print image[0] " " image[31] "\n"
  exit 0
}

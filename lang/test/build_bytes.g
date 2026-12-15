-- expect: ok
-- suspends: fn main
-- The boot channel typed and the forms over bytes (lang.md 2, "The ABI,
-- generated"; docs/lang_plan.md A6c). BootPort (arr byte) is a channel of a
-- C peer's messages: each is sent as the bytes of a rec (encode, send; or
-- sendraw with the capability that goes beside it, a Memory's clone or
-- the sending handle of the channel its answer comes on) and received as bytes
-- that decode verifies per kind, after load read the leading word; store
-- and load are the typed accesses into a mapped object; a scalar's name
-- converts a number to its width, checked; sha256 names bytes. It cannot
-- run without a peer: the test is the C it builds to. The glang-peer shape
-- is lang/test/build_peer.g, since a program's boot channel has one type.
type Hello = rec kind u32, n i32, ok bool
type Reply = enum Ack n int | Nack
type Hdr = rec head u64, tail u64
fn main incoming cap Mailbox = {
  let out, inbox = std.mailbox.split arr byte incoming
  let m = try memcreate 4096
  let bytes = try map m
  store bytes 0 (Hdr { 1, 2 })
  let head = int (load u64 bytes 0)
  store bytes 0 (Hdr { u64 (head + 1), 2 })
  try sendraw out bytes[0..8] (Some (clone m))
  try sendraw out (encode (Hello { 1, i32 head, true })) (Some m)
  try send out (encode (Hello { 2, -1, false }))
  let answer, answers = channel Hello
  try sendraw out (encode (Hello { 3, 0, true })) answer
  if let h = recv answers then print h.n "\n"
  for msg in inbox {
    let kind = load u32 msg 0
    if kind == 1 then { let h = try decode Hello msg; print h.n " " h.ok "\n" } else if kind == 2 then {
      if let r = decode Reply msg then match r { Ack n => print n "\n"; Nack => print "nack\n" } else print "malformed\n"
    } else break
  }
  let digest = sha256 bytes[0..16]
  print (u64 digest[0]) " " (byte 200) " " (float head) " " (i16 (-3)) "\n"
  exit 0
}

-- The two 48-byte Cells in lang/test/build_link_arr.g each have
-- an Item at offset 0, a Slot at 16 and a relative link at 40.
-- The Full variant has a live Item, but cannot be a link target.
fn main incoming cap Mailbox = {
  let out, inbox = std.mailbox.split arr byte incoming
  let memory = try memcreate 4096
  let bytes = try map memory
  store bytes 48 (int 42)
  store bytes 88 (i32 (-88))
  try sendraw out bytes[0..95] None
  try sendraw out bytes[0..96] None
  store bytes 16 (byte 1)
  store bytes 40 (i32 (-16))
  try sendraw out bytes[0..96] None
  store bytes 40 (i32 8)
  try sendraw out bytes[0..96] None
  let reply = try recv inbox
  assert reply.len == 96 && load int reply 48 == 42
  assert load i32 reply 40 == 8 && load i32 reply 88 == -88
  print "links: ok\n"
}

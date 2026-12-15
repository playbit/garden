-- An eager representation and a provider both exceed a full Bedrock
-- message queue. The other thirty representations exercise manifest streaming.
const SIZE int = 100001

fn value i int, format u16 -> byte = byte ((i + int format * 17) % 251)

fn main startup std.start.Grants = {
  use std.clipboard
  var grants = startup
  var client = try clipboard.open (ref grants)
  let four = u32 4
  var q = clipboard.Head { request = four, offer = 66 }
  assert clipboard.begin (ref client.clipboard) q.request q.offer 1
  var bytes = arr SIZE byte
  for i in 0..SIZE { bytes[i] = value i 0 }
  for n in 0..32 {
    q.format = u16 n
    var name = arr 2 byte
    name[0] = 97
    name[1] = byte (65 + n)
    assert clipboard.format (ref client.clipboard) q name (n != 0)
    if n == 0 then assert clipboard.payload (ref client.clipboard) q bytes
  }
  assert clipboard.emit (ref client.clipboard) { op = clipboard.PUBLISH, request = four, offer = 66 } ""
  for i in 0..SIZE { bytes[i] = value i 31 }
  for packet in client.clipboard.inbox {
    let h = clipboard.header packet
    if h.op == clipboard.DONE then {
      assert packet[clipboard.HEADER] == clipboard.OK
      print "clipboard-bulk: published\n"
    } else if h.op == clipboard.READ then {
      assert h.offer == 66 && h.item == 0 && h.format == 31
      assert clipboard.payload (ref client.clipboard) h bytes
    }
  }
}

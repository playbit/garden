-- An eager representation and a provider both exceed a full supervisor
-- message queue. The other thirty representations exercise manifest streaming.
const SIZE int = 100001

fn value i int, format u16 -> byte = byte ((i + int format * 17) % 251)

fn main = {
  var client = try std.clipboard.open ()
  let four = u32 4
  var q = std.clipboard.Head { request = four, offer = 66 }
  assert std.clipboard.begin (ref client.clipboard) q.request q.offer 1
  var bytes = arr SIZE byte
  for i in 0..SIZE { bytes[i] = value i 0 }
  for n in 0..32 {
    q.format = u16 n
    var name = arr 2 byte
    name[0] = 97
    name[1] = byte (65 + n)
    assert std.clipboard.format (ref client.clipboard) q name (n != 0)
    if n == 0 then assert std.clipboard.payload (ref client.clipboard) q bytes
  }
  assert std.clipboard.emit (ref client.clipboard) std.clipboard.Head { op = std.clipboard.PUBLISH, request = four, offer = 66 } ""
  for i in 0..SIZE { bytes[i] = value i 31 }
  for packet in client.clipboard.inbox {
    let h = std.clipboard.header packet
    if h.op == std.clipboard.DONE then {
      assert packet[std.clipboard.HEADER] == std.clipboard.OK
      print "clipboard-bulk: published\n"
    } else if h.op == std.clipboard.READ then {
      assert h.offer == 66 && h.item == 0 && h.format == 31
      assert std.clipboard.payload (ref client.clipboard) h bytes
    }
  }
}

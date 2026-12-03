-- Private init grant for the provider. The UDP send and receive handles
-- refer to the same datagram device.
type Grants = rec udp wchan arr byte, packets rchan arr byte, calls rchan Request

type Address = rec port u16, ip arr 4 byte
type Datagram = rec kind u16, port u16, ip arr 4 byte

type Timer = rec
  kind u16,
  reserved u16,
  zero u32,
  deadline u64

fn sendpacket g ref Grants, peer ref Address, bytes str -> bool = {
  if bytes.len == 0 || bytes.len > 1452 then return false
  var pkt = arr 1460 byte
  store pkt 0 Datagram { 1, peer.port, peer.ip }
  for i in 0..bytes.len { pkt[8 + i] = bytes[i] }
  sendraw g.udp pkt[0..8 + bytes.len] None
}

fn timer g ref Grants, deadline MonoTime -> bool = sendraw g.udp (encode Timer { kind = 2, deadline = u64 deadline }) None

type Route = rec kind u16, reserved u16, resolver arr 4 byte

-- Asks the device to say when datagrams have somewhere to go. Its answer is
-- eight bytes among the packets, with the current DNS server or four zeros.
fn route g ref Grants -> bool = sendraw g.udp (encode Route { kind = 3 }) None

fn same a ref Address, d ref Datagram -> bool = {
  if a.port != d.port then return false
  for i in 0..4 { if a.ip[i] != d.ip[i] then return false }
  true
}

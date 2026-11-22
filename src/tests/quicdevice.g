-- ./run.sh incognito=1 quic=0 quic_client=1 _build/tests/quicdevice.g.bin _build/tests/counter.bin
-- Exercise the private G provider grant on a freshly booted device.
-- Linux refuses this destination because the socket has no SO_BROADCAST.
fn main = {
  let bootout, boot = endpoint std.quic.device.Grants
  var grants = try recv boot
  let local, reader = channel arr byte
  var bytes = arr 257 byte
  assert !randombytes local bytes[0..1]
  assert !randombytes grants.udp bytes
  assert !randombytes grants.udp bytes[0..0]
  assert randombytes grants.udp bytes[0..256]
  var other = arr 32 byte
  assert randombytes grants.udp other
  var distinct = false
  for i in 0..32 { distinct = distinct || bytes[i] != other[i] }
  assert distinct && bytes[256] == 0
  var broadcast = std.quic.device.Address { port = 443 }
  for i in 0..4 { broadcast.ip[i] = 255 }
  assert !std.quic.device.sendpacket grants broadcast "x"
  let due = clock () + 5000000
  try std.quic.device.timer grants due
  let record = try recv grants.packets
  let timer = try decode std.quic.device.Timer record
  assert timer.kind == 2 && timer.reserved == 0 && timer.zero == 0 && int timer.deadline == due
  assert clock () >= due && walltime () > 0
  print "quicdevice: bounded entropy, refused broadcast and monotonic expiry\n"
}

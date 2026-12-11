-- ./run.sh incognito=1 quic=0 quic_client=1 _build/tests/quic_device.g.bin _build/tests/counter.bin
-- Exercise the private G provider grant on a freshly booted device.
-- Linux refuses this destination because the socket has no SO_BROADCAST.
fn main = {
  use std.quic.device
  let _, boot = endpoint device.Grants
  var grants = try recv boot
  var broadcast = device.Address { port = 443 }
  for i in 0..4 { broadcast.ip[i] = 255 }
  assert !device.sendpacket grants broadcast "x"
  let due = monotime () + 5ms
  try device.timer grants due
  let record = try recv grants.packets
  let timer = try decode device.Timer record
  assert timer.kind == 2 && timer.reserved == 0 && timer.zero == 0 && int timer.deadline == int due
  assert monotime () >= due && walltime () > 0
  print "quic_device: refused broadcast and monotonic expiry\n"
}

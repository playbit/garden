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
  try device.route grants
  select {
    recv grants.packets message => {
      let record = try message
      let route = try decode device.Route record
      assert route.kind == 3 && route.reserved == 0
    }
    until (monotime () + 5sec) => panic "no UDP route"
  }
  print "quic_device: refused broadcast and received route\n"
}

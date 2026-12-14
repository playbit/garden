-- The only startup argument is the prefilled reader. Use both ends
-- from each record and check that closing the writer follows the FIFO.
-- Keep ready until exit. EOF then tells the launcher it can drop the Cell.
fn main = {
  let _, boot = endpoint std.gateway.Boot
  var first = select {
    recv boot m => try m
    default => panic "missing first boot message"
  }
  var second = try recv boot
  assert first.kind == 0 && second.kind == u32 sys.BootClient
  if let _ = recv boot then panic "unexpected third boot message"
  let commands = first.control
  let shown = first.ready
  let out = second.send
  let inbox = second.recv
  let ready = try shown
  let command = try recv (try commands)
  assert command.cell == 17
  try send ready std.scene.host.Boot { cell = 18 }
  try send (try out) (encode (int 41))
  let answer = try decode int (try recv (try inbox))
  try send ready std.scene.host.Boot { cell = u32 answer }
  exit 0
}

-- Only the clone owns the prefilled reader when we take the first request.
-- In the two-record run, closing the writer follows the FIFO.
fn main = {
  let _, original = endpoint std.gateway.Boot
  let boot = clone original
  drop original
  var first = select {
    recv boot m => try m
    default => panic "missing first boot message"
  }
  if first.kind == u32 sys.BootClient then {
    drop boot
    let report = first.send
    let gate = first.recv
    try send (try report) (encode first.code)
    exit (try decode int (try recv (try gate)))
  } else {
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
}

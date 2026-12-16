-- The only startup argument is the prefilled reader. Use both ends
-- from each record and check that closing the writer follows the FIFO.
-- Keep ready until exit. EOF then tells the launcher it can drop the Cell.
fn initialize -> int = {
  let _, _ = channel int 1
  42
}

global initialized int = initialize ()

fn main original rchan std.gateway.Boot = {
  assert initialized == 42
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

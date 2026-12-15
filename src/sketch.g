-- A local drawing desk. The only display owner is the launcher. Each
-- program gets its own tile, input and subscription to the same paper.
-- The display grant must stay local. A depth above 16 keeps this
-- Channel entirely inside the display owner.
fn main = {
  let ready, init = endpoint std.scene.host.Boot
  let control, boot = channel std.scene.host.Boot 17
  try send control (try recv init)
  let _ = spawn coro sys.desktop.drive boot ready None None
  var book, service = drawing.start ()
  let join, requests = channel bool 1
  let status, joined = channel bool 1
  let first = launch (clone control) (ref book) FIRST client.Controls { Some join, Some joined }
  let _ = spawn coro visits (clone control) book requests status
  loop {
    select {
      recv init note => try send control (try note)
      await first code => exit (try code)
      await service _ => panic "sketch: drawing service stopped"
    }
  }
}

-- A replacement is another start within the same visit. Wait for
-- the old program to end before opening the new subscription.
fn visits control wchan std.scene.host.Boot, source drawing.Book, requests rchan bool, status wchan bool = {
  var book = source
  var id = FIRST
  loop {
    if let request = recv requests then assert request else return
    loop {
      id = id + 1
      let child = launch (clone control) (ref book) id { }
      let code = try await child
      try send control std.scene.host.Boot { kind = u32 sys.BootGone, cell = id }
      if code != client.REPLACE then break
    }
    try send status false
  }
}

-- Use local scene identities above the range of init's cell numbers.
-- The previous scene's last frame can outlive its program.
const FIRST u32 = 0x80000000

fn launch control wchan std.scene.host.Boot, book ref drawing.Book, id u32, controls client.Controls -> cell = {
  let down, inbox = channel std.scene.Msg 16
  let out, up = channel std.scene.host.Up 16
  try send control std.scene.host.Boot { kind = u32 sys.BootClient, cell = id, send = Some down, recv = Some up }
  let boot, input = channel client.Resources 1
  try send boot client.Resources { client.Window { out, inbox }, drawing.open book (id != FIRST), controls }
  try spawn prog client.main input
}

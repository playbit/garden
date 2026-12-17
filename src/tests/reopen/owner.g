-- The compositor gets the same two loans as Home. A private test
-- writer can fault this cell while both mappings are live.
fn main start rchan sys.home.Attempt = {
  var attempt = try recv start
  var grant = try recv attempt.loans
  let reader = attempt.boot
  let boot = try reader
  var message = try recv boot
  let input = message.control
  let reply = message.ready
  let screen = std.scene.host.Boot { kind = u32 sys.BootDisplay, flags = sys.desktop.BOOT_DISPLAY_STAY | sys.desktop.BOOT_DISPLAY_GPU, display = grant.display, memory = grant.scene }
  let _ = spawn coro sys.desktop.own screen (try input) (try reply) None None
  let command = try recv boot
  if command.code != 0 then panic "reopen: display fault\n"
}

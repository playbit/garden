-- The worker acknowledges the last reader drop and waits for its exit
-- code. The empty boot queue would accept another request if still open.
fn reader_first = {
  let boot, inbox = channel std.gateway.Boot 1
  let report, received = channel std.scene.Msg
  let release, gate = channel std.scene.Msg
  try send boot std.gateway.Boot { kind = u32 sys.BootClient, code = 41, send = Some report, recv = Some gate }
  let worker = try spawn prog channel_home.main inbox
  assert try decode int (try recv received) == 41
  assert !send boot std.gateway.Boot { }
  try send release (encode (int 23))
  assert try await worker == 23
}

-- Fill Home's boot FIFO before the program owning its reader exists.
fn main = {
  use std.scene.host std.gateway
  let boot, inbox = channel gateway.Boot 2
  let control, commands = channel host.Boot 16
  let ready, frames = channel host.Boot
  let request, requests = channel std.scene.Msg
  let reply, replies = channel std.scene.Msg
  try send boot gateway.Boot { control = Some commands, ready = Some ready }
  try send boot gateway.Boot { kind = u32 sys.BootClient, send = Some request, recv = Some replies }
  select {
    send boot gateway.Boot { } _ => panic "boot queue exceeded depth two"
    default => { }
  }
  let home = try spawn prog channel_home.main inbox
  drop boot
  try send control host.Boot { cell = 17 }
  let frame = try recv frames
  assert frame.cell == 18
  assert try decode int (try recv requests) == 41
  try send reply (encode (int 42))
  let done = try recv frames
  assert done.cell == 42
  if let _ = recv frames then panic "extra frame"
  assert try await home == 0
  reader_first ()
  print "channel_boot: ok\n"
}

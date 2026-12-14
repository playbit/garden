-- Init supplies devices once. The chosen display owner
-- acknowledges presentation and holds the writer for its lifetime.
type Devices = rec
  display opt cap Display,
  input opt cap Input,
  ring opt cap Memory,
  port opt cap Mailbox

-- Init starts these entries from the selected slot. Only the image's
-- gateway may manage launches. Home gets its own link and the scene.
type Services = rec source prog arr byte, operator prog gateway.Boot, secrets prog vault.Grant

type Link = rec tree opt cap Memory, tx opt wchan std.scene.Msg, rx opt rchan std.scene.Msg

fn run source prog arr byte = {
  use std.scene.host sys.gpu
  let ready, _ = endpoint int
  let reply, inbox = channel Devices 1
  try sendraw ready (encode (int 2)) reply
  var devices = try recv inbox
  let grant, service = channel Link 1
  try sendraw ready (encode Services { source, prog gateway.main, prog vault.main }) grant
  var link = try recv service
  let reader = link.rx
  let replies = try reader
  let attached = try recv replies
  assert try decode int attached == 1
  let relay, gpuin = channel gpu.Boot
  let _ = try spawn prog gpu.main gpuin
  try send relay gpu.Boot { kind = u32 BootGpuRing, ring = devices.ring }
  try send relay gpu.Boot { kind = u32 BootGpu, count = 1, port = devices.port }
  let grants = gpu.client relay
  var stream = try recv grants
  let home, homein = channel std.gateway.Boot 2
  let control, commands = channel host.Boot 16
  let shown, frames = channel host.Boot
  try send home std.gateway.Boot { control = Some commands, ready = Some shown }
  try send home std.gateway.Boot { kind = u32 BootClient, cell = 0xFFFFFFFF, send = link.tx, recv = Some replies }
  let _ = try spawn prog sys.home.main homein
  try send control host.Boot { kind = u32 BootDisplay, flags = BOOT_DISPLAY_GPU, display = devices.display }
  try send control host.Boot { kind = u32 BootInput, input = devices.input }
  try send control host.Boot { kind = u32 BootTree, memory = link.tree }
  try send control host.Boot { kind = u32 BootGpuCell, gpusend = stream.tx, gpurecv = stream.rx }
  var display = Display { frames, grants }
  frame display
  try sendraw ready (encode (int 1)) control
  loop { frame display }
}

type Display = rec frames rchan std.scene.host.Boot, grants rchan std.wgpu.Grant

-- The relay can end even while Home waits for input.
fn frame display ref Display = {
  select {
    recv display.grants _ => panic "desktop: GPU stream ended"
    recv display.frames shown => if shown then { } else panic "display owner ended"
  }
}

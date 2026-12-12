-- A minimal desktop. Init supplies devices once. The chosen display owner
-- acknowledges presentation and holds the writer for its lifetime.
type Devices = rec
  display opt cap Display,
  input opt cap Input,
  ring opt cap Memory,
  port opt cap Mailbox

fn run = {
  use std.scene.host sys.gpu
  let ready, _ = endpoint int
  let reply, inbox = channel Devices 1
  try sendraw ready (encode (int 2)) reply
  var devices = try recv inbox
  let relay, gpuin = channel gpu.Boot
  let _ = try spawn prog gpu.main gpuin
  try send relay gpu.Boot { kind = u32 BootGpuRing, ring = devices.ring }
  try send relay gpu.Boot { kind = u32 BootGpu, count = 1, port = devices.port }
  var stream = gpu.client relay
  let home, homein = channel std.gateway.Boot 2
  let control, commands = channel host.Boot
  let shown, frames = channel host.Boot
  try send home std.gateway.Boot { control = Some commands, ready = Some shown }
  try send home std.gateway.Boot { kind = u32 BootClient }
  let _ = try spawn prog sys.home.main homein
  try send control host.Boot { kind = u32 BootDisplay, flags = BOOT_DISPLAY_GPU, display = devices.display }
  try send control host.Boot { kind = u32 BootInput, input = devices.input }
  try send control host.Boot { kind = u32 BootGpuCell, gpusend = stream.tx, gpurecv = stream.rx }
  let _ = try recv frames
  try send ready 1
  for _ in frames { }
  panic "display owner ended"
}

-- Init supplies devices once. The chosen display owner
-- acknowledges presentation and holds the writer for its lifetime.
type Devices = rec
  display opt cap Display,
  input opt cap Input,
  ring opt cap Memory,
  port opt cap Mailbox

fn run source prog arr byte = {
  use std.scene.host sys.gpu
  let ready, _ = endpoint int
  let reply, inbox = channel Devices 1
  try sendraw ready (encode (int 2)) reply
  var devices = try recv inbox
  let tree = try memcreate host.TREE_SIZE
  let requests, incoming = channel std.scene.Msg 8
  let answers, replies = channel std.scene.Msg 8
  let operator, grantsin = channel gateway.Operator 1
  let grant, service = channel opt cap Mailbox 1
  let start, gatewayin = channel gateway.Desktop
  let started, status = channel int
  let _ = try spawn prog gateway.desktop gatewayin
  try send start gateway.Desktop { grants = grantsin, service = service, tx = answers, rx = incoming, tree = clone tree, ready = started }
  try sendraw ready (encode (int 3)) operator
  try sendraw ready (encode source) grant
  assert try recv status == 1
  let _ = spawn coro watchgateway status
  let relay, gpuin = channel gpu.Boot
  let _ = try spawn prog gpu.main gpuin
  try send relay gpu.Boot { kind = u32 BootGpuRing, ring = devices.ring }
  try send relay gpu.Boot { kind = u32 BootGpu, count = 1, port = devices.port }
  let grants = gpu.client relay
  var stream = try recv grants
  let _ = spawn coro watch grants
  let home, homein = channel std.gateway.Boot 2
  let control, commands = channel host.Boot
  let shown, frames = channel host.Boot
  try send home std.gateway.Boot { control = Some commands, ready = Some shown }
  try send home std.gateway.Boot { kind = u32 BootClient, send = Some requests, recv = Some replies }
  let _ = try spawn prog sys.home.main homein
  try send control host.Boot { kind = u32 BootDisplay, flags = BOOT_DISPLAY_GPU, display = devices.display }
  try send control host.Boot { kind = u32 BootInput, input = devices.input }
  try send control host.Boot { kind = u32 BootTree, memory = Some tree }
  try send control host.Boot { kind = u32 BootGpuCell, gpusend = stream.tx, gpurecv = stream.rx }
  let _ = try recv frames
  try send ready 1
  for _ in frames { }
  panic "display owner ended"
}

-- Home can be waiting indefinitely for a window tick. Observe EOF directly
-- because a closed channel cannot win a select.
fn watch grants rchan std.wgpu.Grant = {
  let _ = recv grants
  panic "desktop: GPU stream ended"
}

fn watchgateway status rchan int = {
  let _ = recv status
  panic "desktop: gateway ended"
}

-- tests.scene_modes.worker: the scene of tests.scene_modes shown by a
-- worker of this program's own (std.scene.worker): a cell it spawns with
-- its GPU Channel, whose one client it then is, over channels it made.
-- The worker's frame arrives in a Memory object this program made and
-- gave it, keeping a clone, which reads; it prints the frame's SHA-256
-- when it hears FRAME.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_modes/worker.g.bin
-- run: scene_modes: worker: frame sha256 <hex>
-- run: scene_modes: shown
fn main startup cap Mailbox = {
  use std.scene std.scene.host
  let shows = try memcreate (W * H * 4)
  let reads = clone shows
  let px = try map reads
  let gputx, gpurx = std.mailbox.split std.wgpu.Note startup
  let down, inbox = channel scene.Msg 16
  let out, up = channel host.Up
  let _ = try spawn cell scene.worker.serve gputx gpurx down up (u32 W) (u32 H) shows
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  try send out host.Up { kind = u32 scene.MsgRing, object = Some (clone ring) }
  records { n said => scene.put bytes n said }
  try send out host.Up { kind = u32 scene.MsgPresent }
  loop {
    let msg = try recv inbox
    if let kind = scene.kind msg then {
      if kind == scene.MsgRefused then panic "scene_modes: FAILED: a record was refused\n"
      if kind == scene.MsgFrame then {
        say "worker" px[0..W * H * 4]
        print "scene_modes: shown\n"
        return
      }
    }
  }
}

-- tests.scenemodes.worker: the scene of tests.scenemodes shown by a
-- worker of this program's own (std.scene.worker): a cell it spawns with
-- its GPU Channel, whose one client it then is, over channels it made.
-- The worker's frame arrives in a Memory object this program made and
-- gave it, keeping a clone, which reads; it prints the frame's SHA-256
-- when it hears FRAME. Then it puts a text field and text into it, and
-- hears from the worker that the field has text (cell/scene.h,
-- "Fields"), within 30 frames.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/scenemodes/worker.g.bin
-- run: scenemodes: worker: frame sha256 <hex>
-- run: scenemodes: shown
-- run: scenemodes: worker: a field said it has text
fn main = {
  use std.scene std.scene.host
  let shows = try memcreate (W * H * 4)
  let reads = clone shows
  let px = try map reads
  let gputx, gpurx = endpoint std.wgpu.Note
  let down, inbox = channel scene.Msg 16
  let out, up = channel host.Up
  let _ = try spawn cell scene.worker.serve gputx gpurx down up (u32 W) (u32 H) shows
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  try send out host.Up { kind = u32 scene.MsgRing, object = Some (clone ring) }
  records { n said => scene.put bytes n said }
  try send out host.Up { kind = u32 scene.MsgPresent }
  var frames = 0
  loop {
    let msg = try recv inbox
    if let kind = scene.kind msg then {
      if kind == scene.MsgRefused then panic "scenemodes: FAILED: a record was refused\n"
      if kind == scene.MsgField && (try decode scene.FieldSaid msg).len == 1 then {
        print "scenemodes: worker: a field said it has text\n"
        return
      }
      if kind == scene.MsgFrame then {
        scene.tail = int (try decode scene.Frame msg).tail
        if frames == 0 then {
          say "worker" px[0..W * H * 4]
          print "scenemodes: shown\n"
          scene.put bytes scene.Node { id = 40, kind = scene.Field, order = 20, x = 40, y = 400, w = 200, h = 24, color = INK, em = 13.75, weight = 16384, line = 16 } ""
          if !scene.tryfield bytes scene.FieldDone { id = 40, verb = scene.FieldEdit } "x" then panic "scenemodes: FAILED: a field's record into the ring\n"
        }
        frames = frames + 1
        if frames > 30 then panic "scenemodes: FAILED: the worker said nothing of a field in 30 frames\n"
        try send out host.Up { kind = u32 scene.MsgPresent }
      }
    }
  }
}

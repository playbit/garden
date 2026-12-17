-- tests.scene_modes.in_program: the scene of tests.scene_modes in this
-- program's own cell, with no host: the records put into scene 0 of
-- std.scene.store by a call, placed into a frame and drawn with
-- std.paint onto a picture of its own, which std.paint.sdr converts as
-- for a memory Display. It prints the SHA-256 of those bytes.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_modes/in_program.g.bin
-- run: scene_modes: in_program: frame sha256 <hex>
-- run: scene_modes: shown
global frame std.scene.store.Frame

global shown arr 4096000 byte

fn main startup cap Mailbox = {
  use std.wgpu
  wgpu.run startup { g =>
    use std.scene.store std.paint std.paint.sdr
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = sdr.target g (u32 W) (u32 H)
    let ink = paint.target g target.w target.h
    sdr.start g target
    store.make 0
    records { n said =>
      if store.put 0 n said 0 std.scene.NoReason != std.scene.NoReason then panic "scene_modes: FAILED: a record was refused\n"
    }
    var objects = arr 1 store.Objects
    var fonts = paint.emoji.Fonts { }
    store.sync g objects[0] fonts 1
    store.open frame 1 1 1 1
    store.advance 0 1
    store.place frame 0 paint.Clip { 0, 0, f32 W, f32 H, 0 } 0
    frame.drawn = frame.rows.len
    store.draw g fonts frame paint.Screen { f32 W, f32 H, 1 } ink.view
    paint.part g ink.view
    paint.present g ink target.view
    if !sdr.show g shown[0..W * H * 4] then panic "scene_modes: FAILED: the frame was not read back\n"
    say "in_program" shown[0..W * H * 4]
    print "scene_modes: shown\n"
  }
}

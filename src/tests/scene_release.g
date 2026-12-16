-- tests.scene_release: a resource a scene lets go (cell/scene.h,
-- SCENE_MSG_RELEASE), in this program's own cell: images admitted to
-- std.scene.store as a host admits them, named by a box of scene 0,
-- let go, and taken out as a host takes them when no node names them;
-- a frame is drawn with std.paint onto a target of binary16 and its
-- pixels read back as they are.
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.g.bin _build/tests/scene_release.g.bin
-- run: scene_release: an image let go was no name for a record and was kept for the box that showed it, in the frame too; let go twice or never sent it was no one's to let go, and sent again it was the scene's to name
-- run: scene_release: the box showed the next image when it named it, the place of the one taken out went to a third that showed its own pixels, and an image a box going out by a motion showed was kept until the box was gone
-- run: scene_release: 400 images, each shown and let go after the next, took two places in turn, and each of 8 frames among them showed the image it then had
-- run: scene_release: an image two scenes sent and one let go and sent again was the other's all along, no name for the first's records between, and the first's to name again
global frame std.scene.store.Frame

const W int = 128
const H int = 64

-- The frame's pixels.
global px arr 65536 byte

-- How the store took the image sent last.
global last std.scene.store.Admit

-- The names of the images the steps share.
global red arr 32 byte

global green arr 32 byte
global blue arr 32 byte
global white arr 32 byte

-- The image the churn's box shows, its number, and how many times an
-- image of the churn took a place other than the first two.
global shown arr 32 byte

global sent int = 3
global elsewhere int = 0

-- An image of 8 by 8 pixels of color c, a bit each for red, green and
-- blue, its first pixel's bytes n's so that each n is an image of its
-- own: admitted to scene k, and its object put where a host keeps
-- that scene's of it. Its name.
fn imageof o ref std.scene.store.Objects, k int, c int, n int -> arr 32 byte = {
  use std.scene.store
  let obj = try memcreate 4096
  let bytes = try map obj
  for i in 0..64 {
    bytes[i * 4] = if c % 2 != 0 then 255 else 0
    bytes[i * 4 + 1] = if c / 2 % 2 != 0 then 255 else 0
    bytes[i * 4 + 2] = if c / 4 % 2 != 0 then 255 else 0
    bytes[i * 4 + 3] = 255
  }
  bytes[0] = byte (n % 256)
  bytes[1] = byte (n / 256 % 256)
  let r = store.Resource { kind = u32 std.scene.ImageResource, w = 8, h = 8, format = std.scene.FORMAT_RGBA8, size = 256, hash = sha256 bytes[0..256] }
  last = store.admit k r bytes[0..256] true
  if last.how == store.Entered || last.how == store.Shared then o[last.i * store.SCENES + k] = Some std.paint.Mapped { mem = obj, bytes = bytes }
  r.hash
}

-- Such an image of scene 0's.
fn image o ref std.scene.store.Objects, c int, n int -> arr 32 byte = imageof o 0 c n

-- Scene 0's resource i taken out, as a host takes one its client let go
-- and no node names: its object dropped, and the scene's part of the
-- entry.
fn takeout o ref std.scene.store.Objects, i int = {
  o[i * std.scene.store.SCENES] = None
  std.scene.store.unsend i 0
}

-- A box of 8 by 8 at x that shows the whole of the image of that name.
fn box id u32, x f32, name arr 32 byte -> std.scene.Node = {
  var n = std.scene.Node { id = id, kind = std.scene.Box, x = x, w = 8, h = 8, paint = std.scene.ImagePaint, resource = name }
  n.source[2] = 8
  n.source[3] = 8
  n
}

fn why n std.scene.Node -> std.scene.RefusalReason = std.scene.store.put 0 n "" 0 std.scene.NoReason
fn put n std.scene.Node = if why n != std.scene.NoReason then panic "scene_release: FAILED: the scene refused a box\n"

-- The color of the frame's pixel in the middle of a box at x, a bit
-- each for red, green and blue that is more than a half.
fn seen x int -> int = {
  use std.scene.store
  let v = load u64 px[0..65536] (4 * 1024 + (x + 4) * 8)
  var c = 0
  if store.unhalf (v & 0xFFFF) > 0.5 then c = c + 1
  if store.unhalf (v >> 16 & 0xFFFF) > 0.5 then c = c + 2
  if store.unhalf (v >> 32 & 0xFFFF) > 0.5 then c = c + 4
  c
}

-- The next image of the churn in the box, and the one before it let go
-- and taken out, which no node names by then.
fn next o ref std.scene.store.Objects = {
  use std.scene.store
  let was = shown
  sent = sent + 1
  shown = image o (sent % 7 + 1) sent
  if last.how != store.Entered then panic "scene_release: FAILED: an image of the churn was not entered\n"
  if last.i > 1 then elsewhere = elsewhere + 1
  put (box 1 0 shown)
  let i = store.letgo 0 was
  if i < 0 || !store.unnamed 0 i then panic "scene_release: FAILED: an image the box shows no more is named yet, or was not the scene's to let go\n"
  takeout o i
}

const STEPS int = 14

-- The tick of a step's frame: step 5's is past the end of the motion
-- step 4 began.
fn tick step int -> u64 = if step < 5 then u64 (10 + step) else u64 (40 + step)

-- What a step does before its frame.
fn before o ref std.scene.store.Objects, step int = {
  use std.scene.store std.scene
  match step {
    0 => {
      red = image o 1 0
      assert last.how == store.Entered && last.i == 0
      put (box 1 0 red)
    }
    1 => {
      assert store.letgo 0 red == 0
      assert why (box 1 0 red) == scene.BadResource
      assert !store.unnamed 0 0
      assert store.letgo 0 red == -1
      var never = arr 32 byte
      never[0] = 1
      assert store.letgo 0 never == -1
    }
    2 => {
      assert scene.samename (image o 1 0) red && last.how == store.Sent && last.i == 0
      assert why (box 1 0 red) == scene.NoReason
      assert store.letgo 0 red == 0
      green = image o 2 1
      assert last.how == store.Entered && last.i == 1
      assert !store.unnamed 0 0
      put (box 1 0 green)
      assert store.unnamed 0 0
      takeout o 0
      assert why (box 2 16 red) == scene.BadResource
    }
    3 => {
      blue = image o 4 2
      assert last.how == store.Entered && last.i == 0
      put (box 1 0 blue)
      assert store.letgo 0 green == 1 && store.unnamed 0 1
      takeout o 1
      put (box 2 16 blue)
    }
    4 => {
      var out = box 2 40 blue
      out.flags = scene.NODE_EXIT
      out.curve = scene.Linear
      out.duration = 100
      put out
      white = image o 7 3
      assert last.how == store.Entered && last.i == 1
      put (box 1 0 white)
      assert store.letgo 0 blue == 0
      assert !store.unnamed 0 0
      shown = white
    }
    _ => if step > 5 then for _ in 0..50 { next o }
  }
}

-- An image two scenes sent is each one's to let go: taken out of
-- scene 0 it is scene 1's yet and no name for scene 0's records, and
-- scene 0's to name again once it sends it again.
fn shared o ref std.scene.store.Objects = {
  use std.scene.store std.scene
  let both = imageof o 0 3 1000
  assert last.how == store.Entered
  let i = last.i
  assert scene.samename (imageof o 1 3 1000) both && last.how == store.Shared && last.i == i
  assert store.letgo 0 both == i && store.unnamed 0 i
  takeout o i
  assert store.resources[i].used && why (box 3 32 both) == scene.BadResource
  assert scene.samename (imageof o 0 3 1000) both && last.how == store.Shared && last.i == i
  assert why (box 3 32 both) == scene.NoReason
  print "scene_release: an image two scenes sent and one let go and sent again was the other's all along, no name for the first's records between, and the first's to name again\n"
}

-- What a step holds of its frame.
fn after o ref std.scene.store.Objects, step int = {
  use std.scene.store
  match step {
    0 => assert seen 0 == 1
    1 => {
      assert seen 0 == 1
      print "scene_release: an image let go was no name for a record and was kept for the box that showed it, in the frame too; let go twice or never sent it was no one's to let go, and sent again it was the scene's to name\n"
    }
    2 => assert seen 0 == 2
    3 => assert seen 0 == 4 && seen 16 == 4
    4 => {
      assert seen 0 == 7
      assert store.nodeof 0 2 >= 0 && !store.unnamed 0 0
    }
    5 => {
      assert seen 0 == 7
      assert store.nodeof 0 2 < 0 && store.unnamed 0 0
      takeout o 0
      assert store.resources[1].used && !store.resources[0].used
      print "scene_release: the box showed the next image when it named it, the place of the one taken out went to a third that showed its own pixels, and an image a box going out by a motion showed was kept until the box was gone\n"
    }
    _ => {
      assert seen 0 == sent % 7 + 1
      if step == STEPS - 1 then {
        assert sent == 403 && elsewhere == 0 && store.resourcecount == 2 && store.resourcesheld == 404
        print "scene_release: 400 images, each shown and let go after the next, took two places in turn, and each of 8 frames among them showed the image it then had\n"
        shared o
      }
    }
  }
}

-- A frame of scene 0 at that tick, its textures those of the resources
-- the scene has by now, read back.
fn shows g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, o ref std.scene.store.Objects, target std.paint.sdr.Target, id int, when u64 = {
  use std.scene.store std.paint
  store.sync g o fonts (id % 2)
  store.open frame id 1 1 1
  store.advance 0 when
  store.place frame 0 paint.Clip { 0, 0, f32 W, f32 H, 0 } 0
  frame.drawn = frame.rows.len
  store.draw g fonts frame paint.Screen { f32 W, f32 H, 1 } target.view
  paint.part g target.view
  if !paint.sdr.capture g target px[0..65536] then panic "scene_release: FAILED: the frame was not read back\n"
}

-- The frames the test shows, one after another: main draws each from
-- one place, since what draws a frame is compiled into every place
-- that calls it, and is large.
fn main startup cap Mailbox = {
  use std.wgpu
  wgpu.run startup { g =>
    use std.scene.store std.paint
    let adapter = try wgpu.requestadapter g
    let device = try wgpu.adapter.requestdevice g adapter
    paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
    let target = paint.sdr.target g (u32 W) (u32 H)
    store.make 0
    store.setperiod 15625000
    var objects = arr 1 store.Objects
    var fonts = paint.emoji.Fonts { }
    for step in 0..STEPS {
      before objects[0] step
      shows g fonts objects[0] target (step + 1) (tick step)
      after objects[0] step
    }
  }
}

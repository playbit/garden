-- tests.gpushow: a program shows, with a texture of its own device, the
-- texture that a stream it vouched for draws, and reads what it shows
-- (cell/gpu.h, GPU_NOTE_MINT, GPU_SHARE and GPU_PRESENT;
-- std.wgpu.shared), as a client init names, beside the gpu cell alone:
--   ./run.sh incognito=1 gpu=0 _build/apps/gpu.bin _build/tests/gpushow.g.bin
--
-- A painter of the program's own draws on a stream vouched for under
-- the name 7: pictures of half floats, no two of a row and no two rows
-- the same, some past 1, some below 0, some pixels at half their alpha.
-- The program's texture has each byte for byte, one presented before
-- the texture was made and those after, and so has a second texture
-- that names the same one.
--
-- Then that stream ends, and the next one vouched for, under the name
-- 9, is made in its place with its number and its texture's handle.
-- The textures that showed the first keep its last picture, one that
-- names 7 from then on shows nothing, one that names 9 has the new
-- stream's pictures, and so has another after that one is let go.
--
-- The program and its painters are one cell, and std.wgpu has one
-- batch a program: each sends what it holds before the other runs, and
-- no object is released but the texture the test lets go, since an id
-- released is the next one made under on whichever stream.
-- run: gpushow: a texture showed 16384 bytes as a stream vouched for drew them, for a picture presented before it was made and two after, and a second that names the same one had them too; the next stream vouched for had the first one's number and handle, and the first two textures kept the last picture, one that names the first showed nothing, and one that names the second had its pictures
const W int = 64

const H int = 32
const BYTES int = 16384

-- What a painter says: that it drew, that its adapter draws nothing,
-- or that its stream is over.
const DONE int = 1

const NOTHING int = 2
const OVER int = 3

-- A painter's answer: what it says, its stream's number, and the
-- handle of the texture it draws for the program.
type Found = rec
  what int,
  stream u32,
  id u32,
  gen u32

-- A painter as the program holds it: where it is asked and answers.
type Brush = rec asks wchan int, found rchan Found

-- What the program reads a texture with.
type Eye = rec device std.wgpu.Device, queue std.wgpu.Queue, readback std.wgpu.Buffer

-- A picture, and the bytes read back.
global wanted arr 16384 byte

global px arr 16384 byte

fn main = {
  let tx, rx = endpoint std.wgpu.Note
  std.wgpu.connect tx rx false { g => check g }
}

-- Picture n in wanted, half floats, low byte first, red, green, blue
-- and alpha: every color from an eighth up, below 2 where the alpha is
-- 1 and below a half where it is a half, which is every fourth pixel
-- of a row; the red of every eighth row below 0. Picture 0 is zeros.
fn picture n int = {
  for y in 0..H {
    for x in 0..W {
      let o = (y * W + x) * 8
      let half = x % 4 == 3
      for c in 0..3 {
        var v = 0x3000 + (x * 37 + y * 101 + c * 59 + n * 977) % (if half then 0x0800 else 0x1000)
        if c == 0 && y % 8 == 7 && !half then v = v + 0x8000
        if n == 0 then v = 0
        wanted[o + 2 * c] = byte (v % 256)
        wanted[o + 2 * c + 1] = byte (v / 256)
      }
      wanted[o + 6] = 0
      wanted[o + 7] = byte (if n == 0 then 0 else if half then 0x38 else 0x3C)
    }
  }
}

-- The painter asked for picture n, or to end at 0, and its answer. The
-- program's commands go first: the batch is the painter's from here.
fn ask g ref std.wgpu.Gpu, b ref Brush, n int -> Found = {
  std.wgpu.flush g
  try send b.asks n
  try recv b.found
}

-- Whether texture's bytes, read back, are picture n's.
fn has g ref std.wgpu.Gpu, e ref Eye, texture std.wgpu.Texture, n int -> bool = {
  use std.wgpu
  let encoder = wgpu.device.createcommandencoder g e.device
  wgpu.commandencoder.copytexturetobuffer g encoder wgpu.TexelCopyTextureInfo { texture = texture } wgpu.TexelCopyBufferInfo { e.readback, 0, u32 (W * 8), u32 H } wgpu.Extent3D { u32 W, u32 H, 1 }
  wgpu.queue.submit g e.queue (wgpu.commandencoder.finish g encoder)
  let came = wgpu.buffer.mapasync g e.readback wgpu.MAP_READ 0 (u64 BYTES) px[0..BYTES]
  wgpu.buffer.unmap g e.readback
  wgpu.flush g
  picture n
  var same = came
  for i in 0..BYTES { if px[i] != wanted[i] then same = false }
  same
}

-- texture comes to show picture n, which is there once the GPU has
-- passed it: the program waits for nothing else.
fn shows g ref std.wgpu.Gpu, e ref Eye, texture std.wgpu.Texture, n int = {
  for _ in 0..200 { if has g e texture n then return }
  print "gpushow: FAILED: a texture does not show picture " n " as drawn\n"
  panic "gpushow: FAILED\n"
}

-- texture shows picture n and goes on showing it, read eight times.
fn stays g ref std.wgpu.Gpu, e ref Eye, texture std.wgpu.Texture, n int = {
  for _ in 0..8 {
    if !has g e texture n then {
      print "gpushow: FAILED: a texture that is to keep picture " n " shows another\n"
      panic "gpushow: FAILED\n"
    }
  }
}

fn check g ref std.wgpu.Gpu = {
  use std.wgpu std.wgpu.shared
  let mint = clone g.tx
  let adapter = try wgpu.requestadapter g
  if adapter.backend == wgpu.BACKEND_NULL then {
    print "gpushow: not checked: the adapter draws nothing\n"
    return
  }
  let device = try wgpu.adapter.requestdevice g adapter
  var e = Eye { device, wgpu.device.getqueue g device, wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 BYTES, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST } }
  let reply, answer = channel wgpu.Grant 1
  assert sendraw mint (wgpu.mintnote 7) reply
  let asks, todo = channel int 1
  let done, found = channel Found 1
  let _ = spawn coro painter (try recv answer) todo done
  var one = Brush { asks, found }
  let first = ask g (ref one) 1
  assert first.what == DONE
  let a = shared.show g device 7 first.id first.gen (u32 W) (u32 H)
  shows g (ref e) a 1
  let _ = ask g (ref one) 2
  shows g (ref e) a 2
  let b = shared.show g device 7 first.id first.gen (u32 W) (u32 H)
  shows g (ref e) b 2
  let _ = ask g (ref one) 3
  shows g (ref e) a 3
  shows g (ref e) b 3
  assert (ask g (ref one) 0).what == OVER
  stays g (ref e) a 3
  let reply2, answer2 = channel wgpu.Grant 1
  assert sendraw mint (wgpu.mintnote 9) reply2
  let asks2, todo2 = channel int 1
  let done2, found2 = channel Found 1
  let _ = spawn coro painter (try recv answer2) todo2 done2
  var two = Brush { asks2, found2 }
  let second = ask g (ref two) 4
  if second.what != DONE || second.stream != first.stream || second.id != first.id || second.gen != first.gen then {
    print "gpushow: FAILED: stream " first.stream " with the texture " first.id " at " first.gen ", then stream " second.stream " with " second.id " at " second.gen ": not one place used again, so nothing is said of that\n"
    panic "gpushow: FAILED\n"
  }
  let c = shared.show g device 9 second.id second.gen (u32 W) (u32 H)
  shows g (ref e) c 4
  stays g (ref e) a 3
  stays g (ref e) b 3
  let d = shared.show g device 7 first.id first.gen (u32 W) (u32 H)
  stays g (ref e) d 0
  wgpu.texture.release g c
  let f = shared.show g device 9 second.id second.gen (u32 W) (u32 H)
  shows g (ref e) f 4
  let _ = ask g (ref two) 5
  shows g (ref e) f 5
  stays g (ref e) a 3
  stays g (ref e) b 3
  stays g (ref e) d 0
  assert (ask g (ref two) 0).what == OVER
  print "gpushow: a texture showed " BYTES " bytes as a stream vouched for drew them, for a picture presented before it was made and two after, and a second that names the same one had them too; the next stream vouched for had the first one's number and handle, and the first two textures kept the last picture, one that names the first showed nothing, and one that names the second had its pictures\n"
}

-- A painter, on the GPU stream in grant: at its first ask it makes its
-- device and the texture it draws for the program; at each it writes
-- the picture of the ask's number and presents it. At 0 its stream
-- ends, and then it says so.
fn painter grant std.wgpu.Grant, todo rchan int, done wchan Found = {
  use std.wgpu
  var g = grant
  if let tx = g.tx then if let rx = g.rx then wgpu.connect tx rx false { gpu =>
    var s = wgpu.shared.Shared { }
    var queue = wgpu.Queue { }
    for n in todo {
      if n == 0 then break
      var what = DONE
      if queue.id == 0 then {
        let adapter = try wgpu.requestadapter gpu
        if adapter.backend == wgpu.BACKEND_NULL then what = NOTHING else {
          let device = try wgpu.adapter.requestdevice gpu adapter
          queue = wgpu.device.getqueue gpu device
          s = wgpu.shared.make gpu device (u32 W) (u32 H)
        }
      }
      if what == DONE then {
        picture n
        wgpu.queue.writetexture gpu queue wgpu.TexelCopyTextureInfo { texture = s.texture } wanted[0..BYTES] wgpu.TexelCopyBufferLayout { 0, u32 (W * 8) } wgpu.Extent3D { u32 W, u32 H, 1 }
        wgpu.shared.present gpu s
      }
      try send done Found { what, gpu.stream, s.texture.id, s.gen }
    }
  }
  try send done Found { what = OVER }
}

-- std.wgpu.shared: a texture that one program draws and another shows
-- (cell/gpu.h, GPU_SHARE and GPU_PRESENT; docs/m7.md 6). Two programs
-- have two devices, and devices share no texture: each program has a
-- texture of its own device, and the host passes the picture from the
-- one to the other on the GPU when the program that draws says it is
-- drawn. Neither is WebGPU's: a page has one device.
--
-- The program that draws makes one (make), renders into it as into any
-- texture of its device, and presents it (present). It tells the
-- program that shows it the texture's id, its generation and its size,
-- as a client tells its compositor in a record of the scene
-- (std.scene.trytexture, which std.ui.image.show writes). That program
-- is the one that vouched for this one's stream, and no other can show
-- it.
--
-- The program that shows makes its own (show), from those three and
-- its name for the other's stream, binds it in what it draws, and
-- draws anew when a picture has come (fresh). The two meet in the host
-- whichever came first. Either is let go as any texture is
-- (std.wgpu.texture.release), which ends its side: the other's texture
-- stays as it is then.
--
-- Both are RGBA16Float (FORMAT_RGBA16FLOAT). A stream draws four at
-- once (cell/gpu.h, GPU_SHARES_MAX): one more is a texture nobody is
-- shown, with an Error of the device on g.events.

-- A texture the program draws for another to show: the texture, the
-- generation of its handle, which with texture.id names it to the
-- program that shows it, and its size in pixels.
type Shared = rec
  texture Texture,
  gen u32,
  width u32,
  height u32

-- A texture of width by height pixels of device that another program
-- may show: to render into, bind and copy as any. Each side is at
-- least 1 and at most 8192.
fn make g ref Gpu, device Device, width u32, height u32 -> Shared = {
  let h = share g device width height 0 Handle { 0, 0 }
  Shared { Texture { h.id }, h.gen, width, height }
}

-- What the program's commands so far drew on s is the picture: it goes
-- to the texture that shows s, and the batch goes with it. The program
-- waits for nothing. A picture presented while the one before is on
-- its way is passed after it, as s is by then, and one presented before
-- any program shows s is passed when one does.
fn present g ref Gpu, s Shared = {
  mark GPU_PRESENT Present { s.texture.id, 0 } 8
  flush g
}

-- A texture of device that shows the texture another program made and
-- told this one of: name is this program's name for that program's
-- stream, which it gave when it vouched for it (mintnote), id and gen
-- the texture's as that program said them, and width and height its
-- size. It is a texture of zeros until a picture comes, and stays one
-- when the three name no texture that stream draws or the size is not
-- that texture's: what another program said is no error of this one's.
-- It shows that stream and no later one of the name: when the stream
-- ends it keeps the last picture.
fn show g ref Gpu, device Device, name u32, id u32, gen u32, width u32, height u32 -> Texture = {
  if name == 0 then fail "shared.show: a stream of the name 0, which is no name"
  let h = share g device width height name Handle { id, gen }
  Texture { h.id }
}

-- Whether a texture the program shows has had a new picture since this
-- was last asked: what the program then draws finds the picture there.
-- It is as the gpu cell last said it: a program that waits in a select
-- of its own asks after heard.
fn fresh g ref Gpu -> bool = {
  let came = g.fresh
  g.fresh = false
  came
}

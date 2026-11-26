-- tests.wgputest: the test of the wgpu library (docs/m7.md 8, acceptances
-- 2 and 3), a client of the gpu cell that calls every function of the
-- library once. Dawn's adapter and a device, asked for over the wire;
-- a WGSL compute shader made here and compiled by Dawn as the cell
-- runs, a million numbers written to a buffer, squared in a compute
-- pass, copied to a buffer mapped for reading and read back, 4 MiB that
-- come in pieces of a frame, every number checked; a triangle drawn
-- through a render pipeline of a layout of its own, from a vertex
-- buffer and in a color from a uniform buffer, into a texture that is
-- copied to a buffer and read back, every pixel the triangle's color or
-- the color it was cleared to, and the SHA-256 of them all printed,
-- which is the same on every run on one machine; two quads, an instance
-- each from a vertex buffer of whole numbers, each in the color of a
-- texel of a texture written here, the second blended over the first,
-- read back the same way and every pixel checked; a shader that does not
-- compile, whose error comes on the device's events; and the device
-- destroyed, whose loss comes there too. Every object is released.
--
-- With vzrun's wgpu=null every stream gets Dawn's Null backend, which
-- the adapter says: it runs nothing and keeps no contents, so the
-- numbers and the pixels are not checked there, and what the run shows
-- is that the server took every command and every answer came back.
-- ./run.sh gpu=0 _build/apps/gpu.bin _build/tests/wgputest.g.bin
-- ./run.sh gpu=0 wgpu=null _build/apps/gpu.bin _build/tests/wgputest.g.bin
-- run: wgputest: an adapter and a device over the wire in <ms> ms
-- run: wgputest: 1048576 numbers written, squared by a compute shader compiled now, and read back in <ms> ms: every one right
-- run: wgputest: a triangle drawn into a texture of 64 by 64, copied and read back in <ms> ms: <n> pixels the triangle's and the rest cleared, SHA-256 <hex>
-- run: wgputest: two quads in the colors of a texture written here, one blended over the other, read back in <ms> ms: every pixel right
-- run: wgputest: a WGSL compile error: <Dawn's message>
-- run: wgputest: the device destroyed and lost: <Dawn's message>
-- run: wgputest: ok

const COUNT int = 1048576

-- data[i] * data[i], the shader of the compute job that A2 compared with
-- Dawn's own client doing it, its first newline too: u32 arithmetic,
-- which wraps.
const SQUARE str = "\n@group(0) @binding(0) var<storage, read_write> data: array<u32>;\n@compute @workgroup_size(64)\nfn main(@builtin(global_invocation_id) id: vec3<u32>) {\n    let i = id.x;\n    if (i < arrayLength(&data)) {\n        data[i] = data[i] * data[i];\n    }\n}\n"

-- The triangle: its corners from a vertex buffer, its color from a
-- uniform buffer.
const TRIANGLE str = "@group(0) @binding(0) var<uniform> color: vec4<f32>;\n@vertex\nfn vs(@location(0) p: vec2<f32>) -> @builtin(position) vec4<f32> {\n    return vec4<f32>(p, 0.0, 1.0);\n}\n@fragment\nfn fs() -> @location(0) vec4<f32> {\n    return color;\n}\n"

-- The quads: an instance is a quad's corners on the target, in pixels,
-- and the texel whose four numbers, each 0 to 255, are its color, read
-- without a sampler.
const QUADS str = "@group(0) @binding(0) var image: texture_2d<u32>;\nstruct Out {\n    @builtin(position) p: vec4<f32>,\n    @location(0) @interpolate(flat) texel: vec2<u32>,\n};\n@vertex\nfn vs(@builtin(vertex_index) v: u32, @location(0) box: vec4<i32>, @location(1) texel: vec2<u32>) -> Out {\n    let x = f32(select(box.x, box.z, v == 1u || v == 4u || v == 5u));\n    let y = f32(select(box.y, box.w, v == 2u || v == 3u || v == 5u));\n    var o: Out;\n    o.p = vec4<f32>(x / 32.0 - 1.0, 1.0 - y / 32.0, 0.0, 1.0);\n    o.texel = texel;\n    return o;\n}\n@fragment\nfn fs(i: Out) -> @location(0) vec4<f32> {\n    return vec4<f32>(textureLoad(image, i.texel, 0)) / 255.0;\n}\n"

-- A name the shader never declared.
const BROKEN str = "@fragment\nfn fs() -> @location(0) vec4<f32> {\n    return colour;\n}\n"

-- The texture's side, in pixels: a row of it is 256 bytes, which a copy
-- to a buffer wants a row to be a multiple of.
const SIDE int = 64

const PIXELS int = 16384

-- The corners in clip space, and the color, as the buffers hold them.
type Corners = rec
  ax f32,
  ay f32,
  bx f32,
  by f32,
  cx f32,
  cy f32

type Rgba = rec
  r f32,
  g f32,
  b f32,
  a f32

fn main = std.wgpu.run { g => test g }

fn test g ref std.wgpu.Gpu = {
  let freq = hz ()
  if freq == 0 then fail "CNTFRQ_EL0 is zero"
  let t0 = ticks ()
  let adapter = try std.wgpu.requestadapter g
  let dev = try std.wgpu.adapter.requestdevice g adapter
  print "wgputest: an adapter and a device over the wire in " (ms (ticks () - t0) freq) " ms\n"
  let nothing = adapter.backend == std.wgpu.BACKEND_NULL
  if nothing then print "wgputest: on Dawn's Null backend, which runs nothing and keeps no contents: what comes back is not checked\n"
  let queue = std.wgpu.device.getqueue g dev
  squares g dev queue nothing freq
  triangle g dev queue nothing freq
  quads g dev queue nothing freq
  broken g dev queue
  std.wgpu.queue.release g queue
  std.wgpu.device.destroy g dev
  std.wgpu.device.lost g dev
  var lost = false
  var more = true
  while more {
    select {
      recv g.events e => match e {
        std.wgpu.Lost d r m => {
          if lost || d.id != dev.id || r != std.wgpu.LOST_DESTROYED then unexpected e
          print "wgputest: the device destroyed and lost: " m "\n"
          lost = true
        }
        std.wgpu.Error d k m => unexpected e
      }
      default => { more = false }
    }
  }
  if !lost then fail "the device's loss is not on its events"
  std.wgpu.device.release g dev
  std.wgpu.adapter.release g adapter
  print "wgputest: ok\n"
}

-- The compute job.
fn squares g ref std.wgpu.Gpu, dev std.wgpu.Device, queue std.wgpu.Queue, nothing bool, freq int = {
  let t = ticks ()
  let bytes = u64 (COUNT * 4)
  let module = std.wgpu.device.createshadermodule g dev SQUARE
  let pipeline = std.wgpu.device.createcomputepipeline g dev module "main"
  let storage = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { bytes, std.wgpu.BUFFER_STORAGE + std.wgpu.BUFFER_COPY_SRC + std.wgpu.BUFFER_COPY_DST }
  let readback = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { bytes, std.wgpu.BUFFER_MAP_READ + std.wgpu.BUFFER_COPY_DST }
  let inmem = try memcreate (COUNT * 4)
  let numbers = try map inmem
  for i in 0..COUNT { store numbers (i * 4) (u32 i) }
  std.wgpu.queue.writebuffer g queue storage 0 numbers[0..12]
  std.wgpu.queue.writebuffer g queue storage 12 numbers[12..COUNT * 4]
  let layout = std.wgpu.computepipeline.getbindgrouplayout g pipeline 0
  var entries = arr 1 std.wgpu.BindGroupEntry
  entries[0] = std.wgpu.BindGroupEntry { binding = 0, buffer = storage, size = bytes }
  let group = std.wgpu.device.createbindgroup g dev layout entries[0..1]
  let encoder = std.wgpu.device.createcommandencoder g dev
  let pass = std.wgpu.commandencoder.begincomputepass g encoder
  std.wgpu.computepass.setpipeline g pass pipeline
  std.wgpu.computepass.setbindgroup g pass 0 group
  std.wgpu.computepass.dispatchworkgroups g pass (u32 (COUNT / 64)) 1 1
  std.wgpu.computepass.end g pass
  std.wgpu.commandencoder.copybuffertobuffer g encoder storage 0 readback 0 bytes
  let commands = std.wgpu.commandencoder.finish g encoder
  std.wgpu.queue.submit g queue commands
  let outmem = try memcreate (COUNT * 4)
  let out = try map outmem
  if !std.wgpu.buffer.mapasync g readback std.wgpu.MAP_READ 0 bytes out then fail "the readback buffer was not mapped"
  var wrong = 0
  for i in 0..COUNT { if int (load u32 out (i * 4)) != i * i % 4294967296 then wrong = wrong + 1 }
  std.wgpu.buffer.unmap g readback
  print "wgputest: " COUNT " numbers written, squared by a compute shader compiled now, and read back in " (ms (ticks () - t) freq) " ms: "
  if nothing then print "not checked\n" else if wrong == 0 then print "every one right\n" else print wrong " WRONG\n"
  std.wgpu.commandbuffer.release g commands
  std.wgpu.computepass.release g pass
  std.wgpu.commandencoder.release g encoder
  std.wgpu.bindgroup.release g group
  std.wgpu.bindgrouplayout.release g layout
  std.wgpu.buffer.release g readback
  std.wgpu.buffer.release g storage
  std.wgpu.computepipeline.release g pipeline
  std.wgpu.shadermodule.release g module
  if !std.wgpu.queue.onsubmittedworkdone g queue then fail "the work done after the compute job"
  quiet g
  if !nothing && wrong != 0 then exit 1
}

-- The render job.
fn triangle g ref std.wgpu.Gpu, dev std.wgpu.Device, queue std.wgpu.Queue, nothing bool, freq int = {
  let t = ticks ()
  let module = std.wgpu.device.createshadermodule g dev TRIANGLE
  var entries = arr 1 std.wgpu.BindGroupLayoutEntry
  entries[0] = std.wgpu.BindGroupLayoutEntry { 0, std.wgpu.STAGE_FRAGMENT, std.wgpu.BINDING_UNIFORM }
  let layout = std.wgpu.device.createbindgrouplayout g dev entries[0..1]
  var layouts = arr 1 std.wgpu.BindGroupLayout
  layouts[0] = layout
  let plan = std.wgpu.device.createpipelinelayout g dev layouts[0..1]
  var buffers = arr 1 std.wgpu.VertexBufferLayout
  buffers[0] = std.wgpu.VertexBufferLayout { 8, std.wgpu.STEP_VERTEX, 1 }
  var attributes = arr 1 std.wgpu.VertexAttribute
  attributes[0] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_FLOAT32X2, 0, 0 }
  var targets = arr 1 std.wgpu.ColorTargetState
  targets[0] = std.wgpu.ColorTargetState { format = std.wgpu.FORMAT_RGBA8UNORM, writemask = std.wgpu.COLOR_WRITE_ALL }
  let desc = std.wgpu.RenderPipelineDescriptor { layout = plan, vertex = module, fragment = module, topology = std.wgpu.TOPOLOGY_TRIANGLE_LIST }
  let pipeline = std.wgpu.device.createrenderpipeline g dev desc "vs" buffers[0..1] attributes[0..1] "fs" targets[0..1]
  let same = std.wgpu.renderpipeline.getbindgrouplayout g pipeline 0
  let size = std.wgpu.Extent3D { u32 SIDE, u32 SIDE, 1 }
  let texture = std.wgpu.device.createtexture g dev std.wgpu.TextureDescriptor { size, std.wgpu.FORMAT_RGBA8UNORM, std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
  let view = std.wgpu.texture.createview g texture
  let vertices = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { 24, std.wgpu.BUFFER_VERTEX + std.wgpu.BUFFER_COPY_DST }
  let color = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { 16, std.wgpu.BUFFER_UNIFORM + std.wgpu.BUFFER_COPY_DST }
  let readback = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { u64 PIXELS, std.wgpu.BUFFER_MAP_READ + std.wgpu.BUFFER_COPY_DST }
  std.wgpu.queue.writebuffer g queue vertices 0 (encode Corners { -0.5, -0.5, 0.5, -0.5, 0.0, 0.5 })
  std.wgpu.queue.writebuffer g queue color 0 (encode Rgba { 1.0, 0.4, 0.2, 1.0 })
  var groupentries = arr 1 std.wgpu.BindGroupEntry
  groupentries[0] = std.wgpu.BindGroupEntry { binding = 0, buffer = color, size = 16 }
  let group = std.wgpu.device.createbindgroup g dev layout groupentries[0..1]
  let encoder = std.wgpu.device.createcommandencoder g dev
  var attachments = arr 1 std.wgpu.RenderPassColorAttachment
  attachments[0] = std.wgpu.RenderPassColorAttachment { view, std.wgpu.Color { 0.0, 0.0, 0.0, 1.0 }, std.wgpu.LOAD_CLEAR, std.wgpu.STORE_STORE }
  let pass = std.wgpu.commandencoder.beginrenderpass g encoder attachments[0..1]
  std.wgpu.renderpass.setpipeline g pass pipeline
  std.wgpu.renderpass.setbindgroup g pass 0 group
  std.wgpu.renderpass.setvertexbuffer g pass 0 vertices 0 std.wgpu.WHOLE_SIZE
  std.wgpu.renderpass.draw g pass 3 1 0 0
  std.wgpu.renderpass.end g pass
  let source = std.wgpu.TexelCopyTextureInfo { texture, 0, std.wgpu.Origin3D { 0, 0, 0 } }
  let destination = std.wgpu.TexelCopyBufferInfo { readback, 0, u32 (SIDE * 4), u32 SIDE }
  std.wgpu.commandencoder.copytexturetobuffer g encoder source destination size
  let commands = std.wgpu.commandencoder.finish g encoder
  std.wgpu.queue.submit g queue commands
  var pixels = arr PIXELS byte
  if !std.wgpu.buffer.mapasync g readback std.wgpu.MAP_READ 0 (u64 PIXELS) pixels[0..PIXELS] then fail "the triangle's readback buffer was not mapped"
  std.wgpu.buffer.unmap g readback
  var drawn = 0
  var other = 0
  for i in 0..PIXELS / 4 {
    let p = load u32 pixels[0..PIXELS] (i * 4)
    if p == TRIANGLE_RGBA then drawn = drawn + 1 else if p != CLEAR_RGBA then other = other + 1
  }
  let hash = sha256 pixels[0..PIXELS]
  print "wgputest: a triangle drawn into a texture of " SIDE " by " SIDE ", copied and read back in " (ms (ticks () - t) freq) " ms: "
  if nothing then print "not checked\n" else print drawn " pixels the triangle's and " (if other == 0 then "the rest cleared" else "SOME NEITHER") ", SHA-256 " (hex hash) "\n"
  std.wgpu.commandbuffer.release g commands
  std.wgpu.renderpass.release g pass
  std.wgpu.commandencoder.release g encoder
  std.wgpu.bindgroup.release g group
  std.wgpu.buffer.release g readback
  std.wgpu.buffer.release g color
  std.wgpu.buffer.release g vertices
  std.wgpu.textureview.release g view
  std.wgpu.texture.release g texture
  std.wgpu.bindgrouplayout.release g same
  std.wgpu.renderpipeline.release g pipeline
  std.wgpu.pipelinelayout.release g plan
  std.wgpu.bindgrouplayout.release g layout
  std.wgpu.shadermodule.release g module
  if !std.wgpu.queue.onsubmittedworkdone g queue then fail "the work done after the render job"
  quiet g
  if !nothing && (drawn == 0 || other != 0) then exit 1
}

-- The pixels as the readback holds them, red in the lowest byte: the
-- triangle's color, 1.0, 0.4, 0.2, as 255, 102, 51, and the clear color,
-- black, both opaque.
const TRIANGLE_RGBA u32 = 0xFF3366FF

const CLEAR_RGBA u32 = 0xFF000000

-- A quad as the vertex buffer holds it, an instance: its corners and
-- its texel.
type Quad = rec
  x0 i32,
  y0 i32,
  x1 i32,
  y1 i32,
  tx u32,
  ty u32

-- The texture job: a texture of two texels written with writetexture, an
-- opaque red and a blue at half alpha, its channels multiplied by it; a
-- pipeline of the layout "auto" whose target blends such a color over
-- what is there; a quad of the red over the left three quarters of the
-- target and one of the blue over the right three, drawn as two
-- instances; the target copied to a buffer and read back. A pixel is
-- the red, the blue over the red or the blue over the black the target
-- was cleared to, by the quarter it is in.
fn quads g ref std.wgpu.Gpu, dev std.wgpu.Device, queue std.wgpu.Queue, nothing bool, freq int = {
  let t = ticks ()
  let module = std.wgpu.device.createshadermodule g dev QUADS
  var buffers = arr 1 std.wgpu.VertexBufferLayout
  buffers[0] = std.wgpu.VertexBufferLayout { 24, std.wgpu.STEP_INSTANCE, 2 }
  var attributes = arr 2 std.wgpu.VertexAttribute
  attributes[0] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_SINT32X4, 0, 0 }
  attributes[1] = std.wgpu.VertexAttribute { std.wgpu.VERTEX_UINT32X2, 16, 1 }
  let over = std.wgpu.BlendComponent { std.wgpu.BLENDOP_ADD, std.wgpu.BLEND_ONE, std.wgpu.BLEND_ONE_MINUS_SRC_ALPHA }
  var targets = arr 1 std.wgpu.ColorTargetState
  targets[0] = std.wgpu.ColorTargetState { std.wgpu.FORMAT_RGBA8UNORM, std.wgpu.COLOR_WRITE_ALL, std.wgpu.BlendState { over, over } }
  let desc = std.wgpu.RenderPipelineDescriptor { vertex = module, fragment = module }
  let pipeline = std.wgpu.device.createrenderpipeline g dev desc "vs" buffers[0..1] attributes[0..2] "fs" targets[0..1]
  let layout = std.wgpu.renderpipeline.getbindgrouplayout g pipeline 0
  let image = std.wgpu.device.createtexture g dev std.wgpu.TextureDescriptor { std.wgpu.Extent3D { 2, 1, 1 }, std.wgpu.FORMAT_RGBA8UINT, std.wgpu.TEXTURE_TEXTURE_BINDING + std.wgpu.TEXTURE_COPY_DST }
  var texels = arr 8 byte
  texels[0] = 255
  texels[3] = 255
  texels[6] = 128
  texels[7] = 128
  std.wgpu.queue.writetexture g queue std.wgpu.TexelCopyTextureInfo { texture = image } texels[0..8] std.wgpu.TexelCopyBufferLayout { 0, 8 } std.wgpu.Extent3D { 2, 1, 1 }
  let imageview = std.wgpu.texture.createview g image
  var entries = arr 1 std.wgpu.BindGroupEntry
  entries[0] = std.wgpu.BindGroupEntry { binding = 0, textureview = imageview }
  let group = std.wgpu.device.createbindgroup g dev layout entries[0..1]
  let size = std.wgpu.Extent3D { u32 SIDE, u32 SIDE, 1 }
  let texture = std.wgpu.device.createtexture g dev std.wgpu.TextureDescriptor { size, std.wgpu.FORMAT_RGBA8UNORM, std.wgpu.TEXTURE_RENDER_ATTACHMENT + std.wgpu.TEXTURE_COPY_SRC }
  let view = std.wgpu.texture.createview g texture
  let instances = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { 48, std.wgpu.BUFFER_VERTEX + std.wgpu.BUFFER_COPY_DST }
  let readback = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { u64 PIXELS, std.wgpu.BUFFER_MAP_READ + std.wgpu.BUFFER_COPY_DST }
  std.wgpu.queue.writebuffer g queue instances 0 (encode Quad { 0, 0, 48, 64, 0, 0 })
  std.wgpu.queue.writebuffer g queue instances 24 (encode Quad { 16, 0, 64, 64, 1, 0 })
  let encoder = std.wgpu.device.createcommandencoder g dev
  var attachments = arr 1 std.wgpu.RenderPassColorAttachment
  attachments[0] = std.wgpu.RenderPassColorAttachment { view, std.wgpu.Color { 0.0, 0.0, 0.0, 1.0 }, std.wgpu.LOAD_CLEAR, std.wgpu.STORE_STORE }
  let pass = std.wgpu.commandencoder.beginrenderpass g encoder attachments[0..1]
  std.wgpu.renderpass.setpipeline g pass pipeline
  std.wgpu.renderpass.setbindgroup g pass 0 group
  std.wgpu.renderpass.setvertexbuffer g pass 0 instances 0 std.wgpu.WHOLE_SIZE
  std.wgpu.renderpass.draw g pass 6 2 0 0
  std.wgpu.renderpass.end g pass
  let source = std.wgpu.TexelCopyTextureInfo { texture, 0, std.wgpu.Origin3D { 0, 0, 0 } }
  let destination = std.wgpu.TexelCopyBufferInfo { readback, 0, u32 (SIDE * 4), u32 SIDE }
  std.wgpu.commandencoder.copytexturetobuffer g encoder source destination size
  let commands = std.wgpu.commandencoder.finish g encoder
  std.wgpu.queue.submit g queue commands
  var pixels = arr PIXELS byte
  if !std.wgpu.buffer.mapasync g readback std.wgpu.MAP_READ 0 (u64 PIXELS) pixels[0..PIXELS] then fail "the quads' readback buffer was not mapped"
  std.wgpu.buffer.unmap g readback
  var wrong = 0
  for i in 0..PIXELS / 4 {
    let x = i % SIDE
    let want = if x < 16 then RED_RGBA else if x < 48 then BLUE_OVER_RED_RGBA else BLUE_OVER_BLACK_RGBA
    if load u32 pixels[0..PIXELS] (i * 4) != want then wrong = wrong + 1
  }
  print "wgputest: two quads in the colors of a texture written here, one blended over the other, read back in " (ms (ticks () - t) freq) " ms: "
  if nothing then print "not checked\n" else if wrong == 0 then print "every pixel right\n" else print wrong " WRONG\n"
  std.wgpu.commandbuffer.release g commands
  std.wgpu.renderpass.release g pass
  std.wgpu.commandencoder.release g encoder
  std.wgpu.buffer.release g readback
  std.wgpu.buffer.release g instances
  std.wgpu.textureview.release g view
  std.wgpu.texture.release g texture
  std.wgpu.bindgroup.release g group
  std.wgpu.textureview.release g imageview
  std.wgpu.texture.release g image
  std.wgpu.bindgrouplayout.release g layout
  std.wgpu.renderpipeline.release g pipeline
  std.wgpu.shadermodule.release g module
  if !std.wgpu.queue.onsubmittedworkdone g queue then fail "the work done after the texture job"
  quiet g
  if !nothing && wrong != 0 then exit 1
}

-- The quads' pixels as the readback holds them, red in the lowest byte:
-- the red; the blue at half alpha over it, which leaves 127 of the red's
-- 255; and the same blue over opaque black.
const RED_RGBA u32 = 0xFF0000FF

const BLUE_OVER_RED_RGBA u32 = 0xFF80007F
const BLUE_OVER_BLACK_RGBA u32 = 0xFF800000

-- A shader that does not compile: its error is the device's, an Error of
-- the kind ERROR_VALIDATION on g.events once a call that waits has had
-- the server's answers.
fn broken g ref std.wgpu.Gpu, dev std.wgpu.Device, queue std.wgpu.Queue = {
  let module = std.wgpu.device.createshadermodule g dev BROKEN
  if !std.wgpu.queue.onsubmittedworkdone g queue then fail "the work done after the broken shader"
  var said = false
  var more = true
  while more {
    select {
      recv g.events e => match e {
        std.wgpu.Error d k m => {
          if said || d.id != dev.id || k != std.wgpu.ERROR_VALIDATION then unexpected e
          print "wgputest: a WGSL compile error: " m "\n"
          said = true
        }
        std.wgpu.Lost d r m => unexpected e
      }
      default => { more = false }
    }
  }
  if !said then fail "no error for a shader that does not compile"
  std.wgpu.shadermodule.release g module
}

-- Nothing on the device's events.
fn quiet g ref std.wgpu.Gpu = select {
  recv g.events e => unexpected e
  default => { }
}

fn unexpected e std.wgpu.Event = {
  print "wgputest: FAILED: the device said "
  std.wgpu.say e
  exit 1
}

-- The 32 bytes of a hash as 64 hexadecimal digits.
fn hex h arr 32 byte -> arr 64 byte = {
  var s = arr 64 byte
  for i in 0..32 {
    s[2 * i] = digit (h[i] / 16)
    s[2 * i + 1] = digit (h[i] % 16)
  }
  s
}

fn digit d byte -> byte = if d < 10 then 48 + d else 87 + d
fn ms t int, freq int -> int = t * 1000 / freq

fn fail what str = {
  print "wgputest: FAILED: " what "\n"
  exit 1
}

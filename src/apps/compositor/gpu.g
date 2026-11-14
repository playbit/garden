-- apps.compositor.gpu: the compositor's renderer on the GPU (docs/m7.md
-- 7), through wgpu. One pipeline draws everything: a rect, an image, a
-- glyph of a text and the cursor are each a quad, an instance of 48 bytes
-- in one vertex buffer, back to front in the order of the tree's walk,
-- blended over what is there as a color already multiplied by its alpha
-- is. The walk clips each quad to its clip as it writes it, so a clip
-- never ends a draw: the draws of a frame are split only where the
-- texture changes.
--
-- The arithmetic is in whole numbers, so that a frame is the same
-- bytes wherever it is drawn, and the hashes of the tests' frames are
-- those of the software renderer this one replaced, which computed the
-- same (docs/m7.md 7): the shader reads an image's and an atlas's texels
-- as the whole numbers they are, with no sampler, at the source's origin
-- and a step in 16.16 a pixel of the node; a glyph's color is the node's
-- times the glyph's coverage in whole numbers; and the target is
-- BGRA8Unorm, which holds what it is given.
--
-- A resource becomes a texture once for each client that sent it, from
-- that client's own object, before the first frame after its hash was
-- checked (sync), and the texture goes with the client or the resource.
-- A client's nodes read its own texture: what a client writes into its
-- object after the hash was checked changes no other client's tile, and
-- its own not at all, the texture having the bytes as they were. The
-- instances of a frame go to the buffer INSTANCES at a time, each such
-- part a submit of its own, so that a frame of any size is drawn from a
-- buffer of one size: the walk stops where the buffer has no room for
-- the next node and goes on from there after the part is drawn (fill).
-- So only frame sends anything while a frame is drawn, the uniform when
-- the target is another and its one call of part, and the walk and what
-- it calls are plain functions.
--
-- With a window the target is the window's surface (docs/m7.md 6),
-- configured at the size the window has in the screen's pixels, whatever
-- that becomes (fit). A unit of the scene is as many whole pixels of the
-- glass each way as the screen has to a point, so the picture is sharp
-- and the size the Mac's own programs have theirs: the vertex stage
-- multiplies and the fragment stage finds a pixel's unit by dividing.
-- Without a surface
-- the target is a texture of the Display's size: capture copies it to a
-- buffer, maps that and has the bytes arrive in the Display's own frame
-- buffer, which the compositor then presents. On the surface such a
-- texture, of the display's size in units, is where the compositor
-- draws the scene once more when it comes to rest, a pixel a unit, for
-- the picture capture reads back into the tree object (cell/scene.h,
-- "The picture"): the picture the path without a window draws.
--
-- An error of the device's is this renderer's own, since it sends
-- nothing a client chose but numbers it has checked: it is printed, and
-- ends the compositor, as the device's loss does.

-- The pipeline's two stages. screen is the target's size in pixels and
-- how many of them a unit of the scene is each way. An
-- instance is box, the quad on the target in units, x0, y0, x1, y1,
-- already clipped; source, where its first
-- pixel reads the texture, x and y, and how far a pixel of the node
-- steps there, in 16.16; inset, how far the box's corner is from the
-- node's; and paint, the color as the scene has it, alpha in the top
-- byte over red, green and blue, each multiplied by it, and the kind: 0
-- a rect of the color, 1 an image, 2 a glyph, the color by its
-- coverage. A texel of no alpha is not drawn.
const SHADER arr byte = "@group(0) @binding(0) var<uniform> screen: vec4<u32>;\n@group(0) @binding(1) var image: texture_2d<u32>;\nstruct Quad {\n    @builtin(position) position: vec4<f32>,\n    @location(0) @interpolate(flat) corner: vec2<i32>,\n    @location(1) @interpolate(flat) source: vec4<u32>,\n    @location(2) @interpolate(flat) inset: vec2<u32>,\n    @location(3) @interpolate(flat) paint: vec2<u32>,\n};\n@vertex\nfn vs(@builtin(vertex_index) v: u32, @location(0) box: vec4<i32>, @location(1) source: vec4<u32>, @location(2) inset: vec2<u32>, @location(3) paint: vec2<u32>) -> Quad {\n    let x = f32(select(box.x, box.z, v == 1u || v == 4u || v == 5u) * i32(screen.z));\n    let y = f32(select(box.y, box.w, v == 2u || v == 3u || v == 5u) * i32(screen.z));\n    var q: Quad;\n    q.position = vec4<f32>(x / f32(screen.x) * 2.0 - 1.0, 1.0 - y / f32(screen.y) * 2.0, 0.0, 1.0);\n    q.corner = box.xy;\n    q.source = source;\n    q.inset = inset;\n    q.paint = paint;\n    return q;\n}\n@fragment\nfn fs(q: Quad) -> @location(0) vec4<f32> {\n    let color = vec4<u32>((q.paint.x >> 16u) & 255u, (q.paint.x >> 8u) & 255u, q.paint.x & 255u, q.paint.x >> 24u);\n    if (q.paint.y == 0u) {\n        return vec4<f32>(color) / 255.0;\n    }\n    let p = vec2<u32>(vec2<i32>(q.position.xy) / i32(screen.z) - q.corner) + q.inset;\n    let texel = textureLoad(image, q.source.xy + ((p * q.source.zw) >> vec2<u32>(16u, 16u)), 0);\n    if (texel.a == 0u) {\n        discard;\n    }\n    if (q.paint.y == 1u) {\n        return vec4<f32>(texel) / 255.0;\n    }\n    return vec4<f32>(color * texel.a / 255u) / 255.0;\n}\n";

-- An instance as the vertex buffer holds it.
type Instance = rec
  x0 i32,
  y0 i32,
  x1 i32,
  y1 i32,
  srcx u32,
  srcy u32,
  stepx u32,
  stepy u32,
  insetx u32,
  insety u32,
  color u32,
  kind u32;

const KIND_RECT u32 = 0;
const KIND_IMAGE u32 = 1;
const KIND_GLYPH u32 = 2;

-- An instance's bytes, and how many the buffer holds: 393,216 bytes,
-- one write command of the wire. Were every instance of a part to read
-- another texture than the one before it, the part's draws would be
-- 8,192 pairs of commands of 32 bytes, half of what the library's batch
-- holds (wgpu.room).
const INSTANCE int = 48;

const INSTANCES int = 8192;
const STAGED int = 393216;

-- The shader's uniform: the target's size in pixels, and a unit's
-- pixels each way.
type Screen = rec
  w u32,
  h u32,
  scale u32,
  pad u32;

-- A texture the shader reads, and the bind group that has it beside the
-- uniform; serial and gen say which resource it was made of and which
-- client's object of it.
type Image = rec
  made bool,
  serial int,
  gen int,
  texture wgpu.Texture,
  view wgpu.TextureView,
  group wgpu.BindGroup;

-- What a frame is drawn with, made once: ids, which name the objects on
-- the wire, and no handles. On the window's surface, onsurface, the
-- target of the renderer's own and the buffer it is read back through
-- are made at the first picture and anew at another size (maketarget).
-- width, height and scale are what the surface was last fitted to (fit);
-- tw and th the target's size, pitch the bytes of a row read back.
type Scene = rec
  onsurface bool,
  fitted bool,
  width u32,
  height u32,
  scale u32,
  tw u32,
  th u32,
  pitch u32,
  surface wgpu.Surface,
  device wgpu.Device,
  queue wgpu.Queue,
  pipeline wgpu.RenderPipeline,
  layout wgpu.BindGroupLayout,
  screen wgpu.Buffer,
  instances wgpu.Buffer,
  target wgpu.Texture,
  targetview wgpu.TextureView,
  readback wgpu.Buffer,
  cursor Image;

global scene Scene = Scene { };

-- The uniform as it was written last: a frame onto another target
-- writes it anew.
global written Screen = Screen { };

-- The resources' textures, one for each client that sent the resource,
-- at resource * CLIENTS + slot, as the compositor holds their objects.
global images fix 1344 Image = fix 1344 Image;

-- The instances written and not yet drawn, how many, and for each the
-- texture it reads: 0 for none, a rect, 1 and its place in images, or
-- USE_CURSOR.
global staged fix 393216 byte;

global uses fix 8192 u16 = fix 8192 u16;
global count int = 0;

const USE_CURSOR int = 1345;

-- Whether the frame being drawn has a pass behind it: the first clears
-- the target, the others draw over what is there.
global cleared bool = false;

-- Where the walk of the frame being drawn stands: the client whose tree
-- it is in, whether that tree's walk has begun, and how much of the
-- walks' stack it holds.
global client int = 0;

global begun bool = false;
global sp int = 0;

-- The device, the pipeline, the buffers, the cursor's texture and the
-- target: the window's surface when there is one, s, which fit
-- configures, else a texture of the Display's size and the buffer it is
-- read back through.
fn start g ref wgpu.Gpu, s opt wgpu.Surface = {
  let adapter = try wgpu.requestadapter g;
  let device = try wgpu.adapter.requestdevice g adapter;
  let module = wgpu.device.createshadermodule g device SHADER;
  var buffers = fix 1 wgpu.VertexBufferLayout;
  buffers[0] = wgpu.VertexBufferLayout { u64 INSTANCE, wgpu.STEP_INSTANCE, 4 };
  var attributes = fix 4 wgpu.VertexAttribute;
  attributes[0] = wgpu.VertexAttribute { wgpu.VERTEX_SINT32X4, 0, 0 };
  attributes[1] = wgpu.VertexAttribute { wgpu.VERTEX_UINT32X4, 16, 1 };
  attributes[2] = wgpu.VertexAttribute { wgpu.VERTEX_UINT32X2, 32, 2 };
  attributes[3] = wgpu.VertexAttribute { wgpu.VERTEX_UINT32X2, 40, 3 };
  let over = wgpu.BlendComponent { wgpu.BLENDOP_ADD, wgpu.BLEND_ONE, wgpu.BLEND_ONE_MINUS_SRC_ALPHA };
  var targets = fix 1 wgpu.ColorTargetState;
  targets[0] = wgpu.ColorTargetState { wgpu.FORMAT_BGRA8UNORM, wgpu.COLOR_WRITE_ALL, wgpu.BlendState { over, over } };
  let pipeline = wgpu.device.createrenderpipeline g device wgpu.RenderPipelineDescriptor { vertex = module, fragment = module } "vs" buffers[0..1] attributes[0..4] "fs" targets[0..1];
  let queue = wgpu.device.getqueue g device;
  let screen = wgpu.device.createbuffer g device wgpu.BufferDescriptor { 16, wgpu.BUFFER_UNIFORM + wgpu.BUFFER_COPY_DST };
  scene = Scene { device = device, queue = queue, pipeline = pipeline, layout = wgpu.renderpipeline.getbindgrouplayout g pipeline 0, screen = screen, instances = wgpu.device.createbuffer g device wgpu.BufferDescriptor { u64 STAGED, wgpu.BUFFER_VERTEX + wgpu.BUFFER_COPY_DST } };
  if let surface = s then {
    scene.onsurface = true;
    scene.surface = surface;
  } else maketarget g mode.w mode.h;
  var arrow = fix 836 byte;
  let shape = CURSOR;
  for i in 0..209 {
    if shape[i] != 32 then {
      let v = if shape[i] == 35 then byte 0 else byte 255;
      arrow[4 * i] = v;
      arrow[4 * i + 1] = v;
      arrow[4 * i + 2] = v;
      arrow[4 * i + 3] = 255;
    };
  };
  scene.cursor = picture g 11 19 arrow[0..836];
  wgpu.shadermodule.release g module;
};

-- The surface fitted to the window: its size in pixels and the screen's
-- pixels to a point as vzrun last said them (g.window), the surface
-- configured anew at that size when it is another, as after a window was
-- resized or moved to another screen. Nothing without a surface, whose
-- target start made, and nothing while the display sleeps: a size said
-- then is the wake's (cell/gpu.h). True when the surface was fitted: the
-- scene's size in units is then width and height divided by scale.
fn fit g ref wgpu.Gpu -> bool = {
  if !scene.onsurface || g.window.asleep then return false;
  let w = g.window.width;
  let h = g.window.height;
  let scale = g.window.scale;
  if scene.fitted && w == scene.width && h == scene.height && scale == scene.scale then return false;
  wgpu.surface.configure g scene.surface wgpu.SurfaceConfiguration { scene.device, wgpu.FORMAT_BGRA8UNORM, wgpu.TEXTURE_RENDER_ATTACHMENT, w, h, wgpu.ALPHA_OPAQUE, wgpu.PRESENT_FIFO };
  scene.fitted = true;
  scene.width = w;
  scene.height = h;
  scene.scale = scale;
  true;
};

-- The renderer's own target, w by h pixels, and the buffer it is read
-- back through, rows of pitch bytes, the multiple of 256 a copy of a
-- texture to a buffer wants: made when there is none of that size, the
-- ones before released.
fn maketarget g ref wgpu.Gpu, w u32, h u32 = {
  if scene.tw == w && scene.th == h then return;
  if scene.tw != 0 then {
    wgpu.buffer.release g scene.readback;
    wgpu.textureview.release g scene.targetview;
    wgpu.texture.release g scene.target;
  };
  scene.tw = w;
  scene.th = h;
  scene.pitch = pitchof w;
  scene.target = wgpu.device.createtexture g scene.device wgpu.TextureDescriptor { wgpu.Extent3D { w, h, 1 }, wgpu.FORMAT_BGRA8UNORM, wgpu.TEXTURE_RENDER_ATTACHMENT + wgpu.TEXTURE_COPY_SRC };
  scene.targetview = wgpu.texture.createview g scene.target;
  scene.readback = wgpu.device.createbuffer g scene.device wgpu.BufferDescriptor { u64 scene.pitch * u64 h, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST };
};

-- The bytes of a row of w pixels read back: w * 4 up to a multiple of
-- 256.
fn pitchof w u32 -> u32 = (w * 4 + 255) / 256 * 256;

-- A texture of w by h from its bytes, RGBA, rows top down, and its bind
-- group.
fn picture g ref wgpu.Gpu, w u32, h u32, bytes view byte -> Image = {
  let size = wgpu.Extent3D { w, h, 1 };
  let texture = wgpu.device.createtexture g scene.device wgpu.TextureDescriptor { size, wgpu.FORMAT_RGBA8UINT, wgpu.TEXTURE_TEXTURE_BINDING + wgpu.TEXTURE_COPY_DST };
  wgpu.queue.writetexture g scene.queue wgpu.TexelCopyTextureInfo { texture = texture } bytes wgpu.TexelCopyBufferLayout { 0, w * 4 } size;
  let view = wgpu.texture.createview g texture;
  var entries = fix 2 wgpu.BindGroupEntry;
  entries[0] = wgpu.BindGroupEntry { binding = 0, buffer = scene.screen, size = 16 };
  entries[1] = wgpu.BindGroupEntry { binding = 1, textureview = view };
  Image { made = true, texture = texture, view = view, group = wgpu.device.createbindgroup g scene.device scene.layout entries[0..2] };
};

-- The textures follow the resources: one whose resource is gone, is
-- another by now, or whose sender is gone or another client in its slot,
-- is released; and a resource a client sent is made a texture from that
-- client's object of it.
fn sync g ref wgpu.Gpu, c ref Caps = {
  for p in 0..RESOURCES * CLIENTS {
    let i = p / CLIENTS;
    let k = p % CLIENTS;
    let sent = resources[i].used && resources[i].sent[k];
    if images[p].made && (!sent || resources[i].serial != images[p].serial || clients[k].gen != images[p].gen) then {
      wgpu.bindgroup.release g images[p].group;
      wgpu.textureview.release g images[p].view;
      wgpu.texture.release g images[p].texture;
      images[p] = Image { };
    };
    if sent && !images[p].made then {
      if let h = c.res[p] then {
        if let v = map h then images[p] = picture g resources[i].r.w resources[i].r.h v[0..int resources[i].r.size];
        c.res[p] = Some h;
      };
      if !images[p].made then fail "a resource with no object to make its texture of";
      images[p].serial = resources[i].serial;
      images[p].gen = clients[k].gen;
    };
  };
};

-- Frame f onto the target: black, then every client's root in its tile,
-- its motions advanced to f first, then the cursor: a
-- part for as much of it as the buffer holds, until it is whole. With
-- tosurface the target is the texture of this tick's drawable, which the
-- compositor draws at a tick that says one is there (docs/m7.md 6), and
-- the frame is presented; else it is the renderer's own, a pixel a unit,
-- for capture. The uniform says which.
fn frame g ref wgpu.Gpu, c ref Caps, f int, tosurface bool = {
  sync g c;
  count = 0;
  cleared = false;
  client = 0;
  begun = false;
  stillmoving = 0;
  let s = if tosurface then Screen { w = scene.width, h = scene.height, scale = scene.scale } else Screen { w = scene.tw, h = scene.th, scale = 1 };
  if s.w != written.w || s.h != written.h || s.scale != written.scale then {
    wgpu.queue.writebuffer g scene.queue scene.screen 0 (encode s);
    written = s;
  };
  var texture = wgpu.Texture { };
  var view = scene.targetview;
  if tosurface then {
    texture = wgpu.surface.getcurrenttexture g scene.surface;
    view = wgpu.texture.createview g texture;
  };
  var whole = false;
  while !whole { whole = fill f; part g view; };
  if tosurface then {
    wgpu.textureview.release g view;
    wgpu.surface.present g scene.surface;
    wgpu.texture.release g texture;
  };
};

-- Instances into the buffer from where the walk stands, until the buffer
-- has no room for the next node, false, or the frame is whole, true: the
-- clients' trees in the order of their tiles, then the cursor, for which
-- the walk leaves an instance free.
fn fill f int -> bool = {
  let tiles = if seen == 0 then 1 else seen;
  let tilew = int mode.w / tiles;
  while client < CLIENTS {
    if clients[client].used && !clients[client].gone && !clients[client].dropped then {
      let tile = Clip { client * tilew, 0, (client + 1) * tilew, int mode.h };
      if !begun then {
        advance client f;
        walks[0] = Walk { id = clients[client].rootfirst, ox = tile.x0, oy = tile.y0, k = tile };
        sp = 1;
        begun = true;
      };
      if !walk client then return false;
    };
    client = client + 1;
    begun = false;
  };
  if cursorshown then {
    let b = clipto Clip { 0, 0, int mode.w, int mode.h } pointerx pointery 11 19;
    if b.x0 < b.x1 && b.y0 < b.y1 then quad b Instance { stepx = 65536, stepy = 65536, insetx = u32 (b.x0 - pointerx), insety = u32 (b.y0 - pointery), kind = KIND_IMAGE } USE_CURSOR;
  };
  true;
};

-- Client k's tree from where its walk stands, depth first, a node
-- before its children, the children in order, then the next sibling, a
-- group moving and scrolling its children and clipping them when it has
-- a size; a quad per rect and image and
-- one per glyph: true when the tree is walked, false when the buffer has
-- no room for the next node's instances, a text's being one a byte at
-- most, with the cursor's kept free. The node stays on the stack then.
fn walk k int -> bool = {
  while sp != 0 {
    let e = walks[sp - 1];
    if e.id == 0 then { sp = sp - 1; continue; };
    let i = node k (u32 e.id);
    let kind = nodes[i].n.kind;
    let most = if kind == NODE_TEXT then int nodes[i].n.textsize else 1;
    if count + most >= INSTANCES then return false;
    let x = e.ox + int nodes[i].curx;
    let y = e.oy + int nodes[i].cury;
    if kind == NODE_RECT then rect e.k x y i else if kind == NODE_IMAGE then image k e.k x y i else if kind == NODE_TEXT then text k e.k x y i;
    walks[sp - 1] = Walk { id = nodes[i].nextsibling, ox = e.ox, oy = e.oy, k = e.k };
    if kind == NODE_GROUP then {
      var cl = e.k;
      if nodes[i].n.w != 0 && nodes[i].n.h != 0 then cl = clipto cl x y (int nodes[i].n.w) (int nodes[i].n.h);
      walks[sp] = Walk { id = nodes[i].firstchild, ox = x + int nodes[i].cursx, oy = y + int nodes[i].cursy, k = cl };
      sp = sp + 1;
    };
  };
  true;
};

-- Node i, a rect at (x, y), within the clip: nothing for a color of no
-- alpha.
fn rect k Clip, x int, y int, i int = {
  let color = nodes[i].n.color;
  let b = clipto k x y (int nodes[i].n.w) (int nodes[i].n.h);
  if b.x0 >= b.x1 || b.y0 >= b.y1 || color >> 24 == 0 then return;
  quad b Instance { color = color, kind = KIND_RECT } 0;
};

-- Node i of client slot, an image at (x, y): its source rectangle
-- scaled to its size by nearest neighbour, a step in 16.16 a pixel, read
-- from where the clip leaves the box, out of the client's own texture of
-- the resource, RGBA8 premultiplied, rows top down.
fn image slot int, k Clip, x int, y int, i int = {
  let n = nodes[i].n;
  if n.w == 0 || n.h == 0 then return;
  let b = clipto k x y (int n.w) (int n.h);
  if b.x0 >= b.x1 || b.y0 >= b.y1 then return;
  quad b Instance { srcx = n.srcx, srcy = n.srcy, stepx = u32 (int n.srcw * 65536 / int n.w), stepy = u32 (int n.srch * 65536 / int n.h), insetx = u32 (b.x0 - x), insety = u32 (b.y0 - y), kind = KIND_IMAGE } ((int nodes[i].resource - 1) * CLIENTS + slot + 1);
};

-- Node i of client slot, text at (x, y): a quad a code point, cell after
-- cell, each the glyph's cell of the font's atlas, tinted by the node's
-- color, the glyph's alpha its coverage, a code point the font lacks its
-- last glyph; nothing of a line the clip leaves none of, or of what is
-- to the clip's right.
fn text slot int, k Clip, x int, y int, i int = {
  let ri = int nodes[i].resource - 1;
  let f = resources[ri].r;
  if y >= k.y1 || y + int f.cellh <= k.y0 then return;
  var gx = x;
  var b = 0;
  while b < int nodes[i].n.textsize && gx < k.x1 {
    let cp, len = codepoint i b;
    b = b + len;
    let glyph = if cp >= f.first && cp - f.first < f.count then cp - f.first else f.count - 1;
    let box = clipto k gx y (int f.cellw) (int f.cellh);
    if box.x0 < box.x1 && box.y0 < box.y1 then quad box Instance { srcx = glyph * f.cellw, stepx = 65536, stepy = 65536, insetx = u32 (box.x0 - gx), insety = u32 (box.y0 - y), color = nodes[i].n.color, kind = KIND_GLYPH } (ri * CLIENTS + slot + 1);
    gx = gx + int f.cellw;
  };
};

-- One more instance, q on the box b, reading the texture use names.
fn quad b Clip, q Instance, use int = {
  var v = q;
  v.x0 = i32 b.x0;
  v.y0 = i32 b.y0;
  v.x1 = i32 b.x1;
  v.y1 = i32 b.y1;
  store staged[0..STAGED] (count * INSTANCE) v;
  uses[count] = u16 use;
  count = count + 1;
};

-- The instances written since the last part, drawn onto view in one
-- pass and submitted: a draw for each run of them that reads one
-- texture, a rect going with either neighbour, since it reads none.
fn part g ref wgpu.Gpu, view wgpu.TextureView = {
  if count != 0 then wgpu.queue.writebuffer g scene.queue scene.instances 0 staged[0..count * INSTANCE];
  let encoder = wgpu.device.createcommandencoder g scene.device;
  var attachments = fix 1 wgpu.RenderPassColorAttachment;
  attachments[0] = wgpu.RenderPassColorAttachment { view, wgpu.Color { 0.0, 0.0, 0.0, 0.0 }, (if cleared then wgpu.LOAD_LOAD else wgpu.LOAD_CLEAR), wgpu.STORE_STORE };
  let pass = wgpu.commandencoder.beginrenderpass g encoder attachments[0..1];
  wgpu.renderpass.setpipeline g pass scene.pipeline;
  wgpu.renderpass.setvertexbuffer g pass 0 scene.instances 0 wgpu.WHOLE_SIZE;
  var i = 0;
  while i < count {
    var use = int uses[i];
    var j = i + 1;
    while j < count && (uses[j] == 0 || use == 0 || int uses[j] == use) {
      if use == 0 then use = int uses[j];
      j = j + 1;
    };
    wgpu.renderpass.setbindgroup g pass 0 (if use == 0 || use == USE_CURSOR then scene.cursor.group else images[use - 1].group);
    wgpu.renderpass.draw g pass 6 (u32 (j - i)) 0 (u32 i);
    i = j;
  };
  wgpu.renderpass.end g pass;
  let commands = wgpu.commandencoder.finish g encoder;
  wgpu.queue.submit g scene.queue commands;
  wgpu.commandbuffer.release g commands;
  wgpu.renderpass.release g pass;
  wgpu.commandencoder.release g encoder;
  cleared = true;
  count = 0;
};

-- The renderer's own target as the frame drawn left it into px, rows of
-- pitch bytes, a frame buffer of the Display or the tree object's
-- picture: copied to a buffer whose mapped range is px, where the bytes
-- arrive (wgpu.buffer.mapasync). Returns once they have.
fn capture g ref wgpu.Gpu, px view byte = {
  let encoder = wgpu.device.createcommandencoder g scene.device;
  wgpu.commandencoder.copytexturetobuffer g encoder wgpu.TexelCopyTextureInfo { texture = scene.target } wgpu.TexelCopyBufferInfo { scene.readback, 0, scene.pitch, scene.th } wgpu.Extent3D { scene.tw, scene.th, 1 };
  let commands = wgpu.commandencoder.finish g encoder;
  wgpu.queue.submit g scene.queue commands;
  wgpu.commandbuffer.release g commands;
  wgpu.commandencoder.release g encoder;
  let size = int scene.pitch * int scene.th;
  if !wgpu.buffer.mapasync g scene.readback wgpu.MAP_READ 0 (u64 size) px[0..size] then fail "the frame was not read back";
  wgpu.buffer.unmap g scene.readback;
};

-- What the device said: nothing, or the compositor ends.
fn said g ref wgpu.Gpu = select {
  recv g.events e => { print "compositor: FAILED: the GPU's device: "; wgpu.say e; exit 1; };
  default => { };
};

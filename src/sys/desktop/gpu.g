-- sys.desktop.gpu: the compositor's renderer on the GPU (docs/m7.md
-- 7), through wgpu. Each box, glyph or cursor outline is a quad,
-- an instance of 128 bytes in one vertex buffer, back to front in
-- the order of the tree's walk, blended
-- over what is there as a color already multiplied by its alpha is. The
-- walk cuts each quad to its rectangular clip as it writes it, so a clip
-- never ends a draw: the draws of a frame are split only where the
-- texture changes. A rounded clip, a CELL node's corners, is a number in
-- the instance, and the shader finds how much of each pixel it leaves.
--
-- Positions are binary32 units. The shader finds how much of each pixel
-- a box and its border cover, and for an image takes the mean of the
-- texels each pixel covers. SDR textures use the Display P3 transfer
-- curve and are linearized by the texture load. HDR texels and scene
-- colors are already linear P3. Premultiply each sample before the
-- weighted sum. Encode straight color and premultiply for blending.
-- An encoded P3 drawable is itself the blending target. Resolve to
-- linear P3 only for a linear surface, the memory Display or a capture.
--
-- A resource becomes a texture once for each client that sent it, from
-- that client's own object, before the first frame after its hash was
-- checked (std.scene.store.sync), and the texture goes with the client
-- or the resource.
-- A client's nodes read its own texture: what a client writes into its
-- object after the hash was checked changes no other client's tile, and
-- its own not at all, the texture having the bytes as they were. The
-- instances of a frame go to the buffer INSTANCES at a time, each such
-- part a submit of its own, so that a frame of any size is drawn from a
-- buffer of one size: the walk stops where the buffer has no room for
-- the next node and goes on from there after the part is drawn (fill).
-- So only frame sends anything while a frame is drawn, through
-- std.scene.store.draw and std.paint, and the walk and what it calls are
-- plain functions.
--
-- With a window the target is the window's surface (docs/m7.md 6),
-- configured at the size the window has in the screen's pixels, whatever
-- that becomes (fit). A unit of the scene is the display's scale in
-- pixels each way, 0.5 to 4 by halves (sys.desktop, halves), which
-- starts as the screen's pixels to a point, so that the picture is the
-- size the Mac's own programs have theirs: both stages multiply by it.
-- Without a surface the target is a linear P3 texture of the Display's
-- size. A final pass converts it to the Display's SDR frame buffer.
-- The inspector reads the linear texture at one pixel per scene unit.
-- Other scales and the window's surface use a separate texture for the
-- picture (std.scene.host.Picture).
--
-- An error of the device's is this renderer's own, since it sends
-- nothing a client chose but numbers it has checked: it is printed, and
-- ends the compositor, as the device's loss does.

-- What a frame is drawn with, made once: ids, which name the objects on
-- the wire, and no handles. width, height and scale are what the
-- window's surface, onsurface, was last fitted to (fit).
type Scene = rec
  onsurface bool,
  fitted bool,
  encoded bool,
  width u32,
  height u32,
  scale u32,
  surface std.wgpu.Surface,
  device std.wgpu.Device,
  cursor cursor.Cursor,
  ink std.paint.Texture,
  inkw u32,
  inkh u32,
  cached bool,
  translatedid int,
  sourcex f32,
  patch std.paint.Texture

global scene Scene = Scene { }

-- The renderer's own targets (std.paint.sdr.Target), each made at its
-- first use and anew at another size (maketarget). DisplayTarget's is the
-- Display's size, without a window, which a frame is drawn into at the
-- display's scale; PictureTarget's the display's size in units, a pixel a
-- unit, for the tree object's picture (sys.desktop, takepicture).
-- frame draws onto one of them or onto SurfaceTarget, the window's.
global targets arr 2 std.paint.sdr.Target = arr 2 std.paint.sdr.Target

type TargetKind = enum#u32 DisplayTarget#0 | PictureTarget#1 | SurfaceTarget#2

-- The device, the pipeline, the buffers, the cursor's texture and the
-- target: the window's surface when there is one, s, which fit
-- configures, else a texture of the Display's size and the buffer it is
-- read back through.
fn start g ref std.wgpu.Gpu, s opt std.wgpu.Surface = {
  use std.wgpu
  let adapter = try wgpu.requestadapter g
  let device = try wgpu.adapter.requestdevice g adapter
  scene = Scene { device = device }
  std.paint.start g device (wgpu.device.getqueue g device) wgpu.FORMAT_RGBA16FLOAT
  if let surface = s then {
    scene.onsurface = true
    scene.surface = surface
  } else {
    maketarget g DisplayTarget (u32 displayw) (u32 displayh)
    std.paint.sdr.start g targets[int (u32 DisplayTarget)]
  }
  scene.cursor = cursor.prepare g
}

-- The surface fitted to the window: its size in pixels and the screen's
-- pixels to a point as vzrun last said them (g.window), the surface
-- configured anew at that size when it is another, as after a window was
-- resized or moved to another screen. Nothing without a surface, whose
-- target start made, and nothing while the display sleeps: a size said
-- then is the wake's (cell/gpu.h). True when the surface was fitted: the
-- scene's size in units is then width and height divided by scale.
-- A top-level blend or blur samples the frame drawn so far.
-- The transfer curve applies to straight color. Keep alpha for the
-- system to decode partially covered pixels over the black window.
fn fit g ref std.wgpu.Gpu -> bool = {
  use std.wgpu
  if !scene.onsurface || g.window.asleep then return false
  let w = g.window.width
  let h = g.window.height
  let scale = g.window.scale
  if scene.fitted && w == scene.width && h == scene.height && scale == scene.scale then return false
  scene.encoded = wgpu.surface.supports g.window wgpu.EdrP3
  let mode = if scene.encoded then wgpu.EdrP3 else wgpu.EdrLinearP3
  let usage = wgpu.TEXTURE_RENDER_ATTACHMENT + (if scene.encoded then wgpu.TEXTURE_TEXTURE_BINDING else 0)
  let alpha = if scene.encoded then wgpu.ALPHA_PREMULTIPLIED else wgpu.ALPHA_OPAQUE
  wgpu.surface.configure g scene.surface wgpu.SurfaceConfiguration { scene.device, mode, usage, w, h, alpha, wgpu.PRESENT_FIFO }
  scene.fitted = true
  scene.width = w
  scene.height = h
  scene.scale = scale
  true
}

-- The renderer's own target of a kind, w by h pixels: made when there is
-- none of that size, the one before released.
fn maketarget g ref std.wgpu.Gpu, kind TargetKind, w u32, h u32 = {
  let t = int (u32 kind)
  if targets[t].w == w && targets[t].h == h then return
  if targets[t].w != 0 then std.paint.sdr.release g targets[t]
  targets[t] = std.paint.sdr.target g w h
}

-- Frame f onto a target: the scenes' rows (std.scene.store.draw), then
-- the cursor, and the last part. Onto SurfaceTarget the target is the
-- texture of this tick's drawable, which the compositor draws at a tick
-- that says one is there (docs/m7.md 6), and the frame is presented;
-- onto DisplayTarget or PictureTarget it is the renderer's own, for
-- capture, at the display's scale or a pixel a unit. The uniform says
-- which.
fn frame g ref std.wgpu.Gpu, fonts ref std.paint.emoji.Fonts, f ref std.scene.host.Snapshot, onto TargetKind, pointeronly bool = {
  use std.paint std.wgpu
  let tosurface = onto == SurfaceTarget
  let t = int (u32 onto)
  let s = if tosurface then paint.Screen { f32 scene.width, f32 scene.height, f.frame.scale } else paint.Screen { f32 targets[t].w, f32 targets[t].h, (if onto == PictureTarget then f.zoom else f.frame.scale) }
  var texture = wgpu.Texture { }
  var view = if tosurface then wgpu.TextureView { } else targets[t].view
  if tosurface then {
    texture = wgpu.surface.getcurrenttexture g scene.surface
    view = wgpu.texture.createview g texture
  }
  let direct = tosurface && scene.encoded
  let compact = paint.renderer.present.id != 0 && tosurface && !direct && f.cursor && s.scale == 1 && f.zoom == 1 && std.outline.gpu.compact g
  let slide = if compact then translation f.frame s else Slide { }
  let span = s.w + 2 * slide.pad
  if !direct && (scene.inkw != u32 span || scene.inkh != u32 s.h) then {
    if scene.inkw != 0 then paint.release g scene.ink
    scene.inkw = u32 span
    scene.inkh = u32 s.h
    scene.ink = paint.target g scene.inkw scene.inkh
    scene.cached = false
  }
  let ink = if direct then view else scene.ink.view
  var patch = compact && pointeronly
  var reuse = patch && scene.cached
  scene.sourcex = 0
  if slide.pad > 0 then {
    patch = true
    reuse = slide.reuse && scene.cached
    scene.sourcex = if reuse then slide.source else slide.pad
    scene.translatedid = f.frame.id
  } else scene.translatedid = 0
  if !reuse then {
    use std.scene.store
    store.preparelayer g (if span == s.w && compact then moving g f.frame s else store.Layer { }) slide.pad
    store.draw g fonts f.frame paint.Screen { span, s.h, s.scale } ink
    if f.cursor && !patch then {
      if f.zoom != 1 then {
        paint.part g ink
        paint.begin g paint.Screen { s.w, s.h, s.scale / f.zoom } f.frame.drawrounds[0..0]
        paint.batch.cleared = true
      } else if !paint.room cursor.QUADS then paint.part g ink
      cursor.draw scene.cursor paint.Clip { 0, 0, f32 f.w, f32 f.h, 0 } f.px f.py
    }
    paint.part g ink
  }
  scene.cached = patch
  if patch then pointerframe g s view f.px f.py else if !direct then paint.present g scene.ink view
  if tosurface then {
    wgpu.texture_view.release g view
    wgpu.surface.present g scene.surface
    wgpu.texture.release g texture
  }
}

-- What the device said: nothing, or the compositor ends.
fn said g ref std.wgpu.Gpu = select {
  recv g.events message => {
    let e = try message
    print "compositor: FAILED: the GPU's device: "
    std.wgpu.say e
    exit 1
  }
  default => { }
}

-- The ink texture has no pointer while it is cached. Only the small
-- rectangle under the cursor needs the usual encoded-space blending.
-- Resolve it alongside the rest of the scene in one surface pass.
fn pointerframe g ref std.wgpu.Gpu, s std.paint.Screen, view std.wgpu.TextureView, x f32, y f32 = {
  use std.paint
  let w = f32 (cursor.WIDTH + 2)
  let h = f32 (cursor.HEIGHT + 2)
  let left = f32 (int (paint.high 0 (x - cursor.ORIGIN - 1)))
  let top = f32 (int (paint.high 0 (y - cursor.ORIGIN - 1)))
  let all = paint.Clip { 0, 0, s.w, s.h, 0 }
  let k = paint.clipto all left top w h
  if scene.patch.group.id == 0 then scene.patch = paint.target g (u32 w) (u32 h)
  if paint.renderer.copypatch.id == 0 then paint.renderer.copypatch = paint.pipeline g "" "copyPatch"
  var none = arr 1 paint.Round
  paint.beginat g paint.Screen { w, h, 1 } left top none[0..0]
  paint.image k { x = left, y = top, w = w, h = h } paint.Source { left + scene.sourcex, top, w, h } scene.ink.group paint.FLAG_ENCODED
  paint.batch.pipes[0] = paint.renderer.copypatch
  cursor.draw scene.cursor k x y
  paint.part g scene.patch.view
  paint.begin g s none[0..0]
  var origin = arr 4 f32
  origin[0] = -scene.sourcex
  paint.shade paint.renderer.present origin
  let box = paint.Box { w = s.w, h = s.h }
  for i in 0..4 { let _ = paint.quad (paint.strip all k i) box { } scene.ink.group }
  var offset = arr 4 f32
  offset[0] = left
  offset[1] = top
  paint.shade paint.renderer.present offset
  let _ = paint.quad k box { } scene.patch.group
  paint.part g view
  paint.shade { } (arr 4 f32)
}

-- At scale one a translated, clipped group can keep its rendered pixels.
-- Check the actual draws from consecutive snapshots, including each
-- glyph packet and the rounded clips, before reusing the GPU texture.
-- Compare clip groups before intersecting them with the display.
-- A partially visible tile can still use the original complete image.
-- A group leaving the viewport can free a rounded clip for a
-- later sibling. Check its effective clip even on a cropped move.
fn translated a ref std.scene.store.Frame, b ref std.scene.store.Frame, first int, end int, dx f32, width f32, cropped bool -> bool = {
  if b.id + 1 != a.id || b.scale != 1 || b.drawn < end then return false
  for j in first..end {
    use std.scene std.ui
    let p = ref a.rows[j]
    let q = ref b.rows[j]
    if p.slot != q.slot || p.lifetime != q.lifetime || p.first != q.first || p.resource != q.resource || p.dim != q.dim || p.fade != q.fade then return false
    if cropped && (a.grouprounds == scene.store.GROUP_ROUNDS || b.grouprounds == scene.store.GROUP_ROUNDS) && p.clip.round != q.clip.round then return false
    if p.tree.node.kind == scene.Group && q.tree.node.kind == scene.Group then {
      if (p.tree.node.w == 0 || p.tree.node.h == 0) && (q.tree.node.w == 0 || q.tree.node.h == 0) then continue
      if !ui.same p.tree.node q.tree.node || p.y != q.y then return false
      if width > 0 && p.tree.node.w == width && p.x == 0 && q.x == 0 then continue
      if p.x != q.x + float dx then return false
      continue
    }
    if emptybox p.tree.node && emptybox q.tree.node then continue
    if p.x != q.x + float dx || p.y != q.y || !ui.same p.tree.node q.tree.node then return false
    if !cropped && (first == 0 || j > first + 1) && (p.clip.x0 != q.clip.x0 + dx || p.clip.x1 != q.clip.x1 + dx || p.clip.y0 != q.clip.y0 || p.clip.y1 != q.clip.y1 || p.clip.round != q.clip.round) then return false
    if p.tree.node.kind == scene.GlyphRun then for i in 0..int p.tree.node.textsize {
      if p.tree.text[i] != q.tree.text[i] then return false
    }
  }
  true
}

-- The UI emits the opaque background immediately before the matching
-- clip group. A live canvas, effect, selection or nested pass needs the
-- ordinary drawing path. Each picture is bounded by the screen.
fn moving g ref std.wgpu.Gpu, f ref std.scene.store.Frame, s std.paint.Screen -> std.scene.store.Layer = {
  use std.scene std.scene.store home.rail
  let none = store.Layer { }
  if f.scale != 1 || s.scale != 1 || s.w > 2048 || s.h > 2048 || f.backdrops != 0 || scene.selection.anchor != scene.selection.head then return none
  if home.frame.count > 1 && rail.moving != home.frame.NONE && !rail.overview () && !rail.transition && !home.dialog () then return railcache g f s
  let start, _ = store.occlusion f s 0
  if start <= 0 || start + 2 >= f.drawn then return none
  let r = ref f.rows[start]
  let c = ref f.rows[start + 1]
  let n = ref r.tree.node
  if c.tree.node.kind != scene.Group || c.x != r.x || c.y != r.y || c.tree.node.w != n.w || c.tree.node.h != n.h then return none
  if r.x < 0 || r.y < 0 || n.w <= 0 || n.h <= 0 || r.x + float n.w > float s.w || r.y + float n.h > float s.h then return none
  let x = f32 r.x
  let y = f32 r.y
  if x < r.clip.x0 || y < r.clip.y0 || x + n.w > r.clip.x1 || y + n.h > r.clip.y1 then return none
  if r.x != float (int x) || r.y != float (int y) || n.w != f32 (int n.w) || n.h != f32 (int n.h) then return none
  var end = start + 2
  while end < f.drawn && f.rows[end].tree.depth > c.tree.depth {
    let d = ref f.rows[end].tree.node
    if d.kind == scene.Canvas || d.kind == scene.Cell || d.kind == scene.Surface || d.paint == scene.EffectPaint || d.paint == scene.BackdropPaint then return none
    end = end + 1
  }
  if end <= start + 2 then return none
  for j in 0..f.scopen { if f.scopes[j].first < end && f.scopes[j].end > start then return none }
  let old = ref scene.host.snapshots[(f.id + 1) % 2].frame
  if old.drawn < end then return none
  let dx = x - f32 old.rows[start].x
  if dx < -s.w || dx > s.w || dx != f32 (int dx) || !translated f old start end dx 0 false then return none
  let previous = store.layer
  let reuse = previous.id == old.id && previous.start == start && previous.end == end && previous.w == int n.w && previous.h == int n.h
  if !reuse && dx == 0 then return none
  store.Layer { id = f.id, start = start, end = end, x = x, y = y, w = int n.w, h = int n.h, reuse = reuse }
}

-- A fading caption can change the composite without changing its
-- children. Compare the scope decisions as well as the draw rows.
fn stationary a ref std.scene.store.Frame, b ref std.scene.store.Frame, split int -> bool = {
  var i = 0
  while i < a.scopen && a.scopes[i].first < split {
    if i >= b.scopen then return false
    let p = ref a.scopes[i]
    let q = ref b.scopes[i]
    if p.first != q.first || p.end != q.end || p.fade != q.fade || p.blend != q.blend || p.forced != q.forced || p.used != q.used || p.direct != q.direct then return false
    if p.px != q.px || p.py != q.py || p.pw != q.pw || p.ph != q.ph then return false
    i = i + 1
  }
  if i < b.scopen && b.scopes[i].first < split then return false
  translated a b 0 split 0 0 false
}

-- The tile's two narrow subtractive edges read the same stationary
-- pixels. Recreate the intervening soft shadow there so the GPU can
-- paint both edges in the main pass. A caption crossing that band,
-- other paint or a different stack uses the ordinary group blends.
global edgepipe std.wgpu.RenderPipeline

fn edges g ref std.wgpu.Gpu, f ref std.scene.store.Frame, s std.paint.Screen, split int, start int -> std.scene.store.Overlay = {
  use std.scene.store std.scene std.paint
  let none = store.Overlay { }
  let first = start - 5
  if first <= split then return none
  var scopes = 0
  for i in 0..f.scopen {
    let sc = ref f.scopes[i]
    if sc.end <= first || sc.first >= start then continue
    if sc.first != first + 1 + scopes * 2 || sc.end != sc.first + 2 || sc.fade != 0 || sc.blend != scene.PlusDarker || sc.forced || !sc.used then return none
    scopes = scopes + 1
  }
  if scopes != 2 then return none
  var q = paint.Instance { }
  var rect = arr 3 paint.Edges
  for i in 0..3 {
    let r = ref f.rows[first + 2 * i]
    let n = ref r.tree.node
    if n.kind != scene.Box || n.paint != scene.ColorPaint || n.flags != 0 || r.fade != 0 || r.dim || n.border != 0 || n.color << 16 != 0 then return none
    if n.radii[1] != n.radii[0] || n.radii[2] != n.radii[0] || n.radii[3] != n.radii[0] then return none
    if r.clip.round != 0 || r.clip.x0 != 0 || r.clip.y0 != 0 || r.clip.x1 != s.w || r.clip.y1 != s.h then return none
    q.radii[i] = n.radii[0]
    rect[i] = store.boxedges r.tree.node r.x r.y 1
  }
  let soft = ref f.rows[first].tree.node
  let near = ref f.rows[first + 2].tree.node
  let rim = ref f.rows[first + 4].tree.node
  if soft.blur <= 0 || near.blur <= 0 || rim.blur != 0 then return none
  let a = rect[0]
  let b = rect[1]
  let c = rect[2]
  if c.left < b.left || c.top < b.top || c.right > b.right || c.bottom > b.bottom then return none
  let k = store.drawnof (ref f.rows[first + 2]) f
  for i in split..first {
    let d = store.drawnof (ref f.rows[i]) f
    if d.x0 < k.x1 && d.x1 > k.x0 && d.y0 < k.y1 && d.y1 > k.y0 then return none
  }
  q.fill = soft.color
  q.border = near.color
  q.borderw = soft.blur
  q.blur = near.blur
  q.radii[3] = f32 (store.unhalf (rim.color >> 48))
  q.srcx = a.left
  q.srcy = a.top
  q.stepx = a.right
  q.stepy = a.bottom
  q.limx0 = c.left
  q.limy0 = c.top
  q.limx1 = c.right
  q.limy1 = c.bottom
  if edgepipe.id == 0 then edgepipe = paint.pipeline g paint.BLEND "shadowEdges"
  store.Overlay { first + 1, edgepipe, k, paint.Box { x = b.left, y = b.top, w = b.right - b.left, h = b.bottom - b.top }, q }
}

-- The raised tile draws last. The stationary prefix and the opaque
-- body are independent pictures. Repaint the caption and edge blends
-- on top of the actual neighboring pixels between them.
-- The original picture may have been clipped by either edge.
-- Repaint when today's viewport reveals previously unseen pixels.
fn railcache g ref std.wgpu.Gpu, f ref std.scene.store.Frame, s std.paint.Screen -> std.scene.store.Layer = {
  use std.scene std.scene.store home.rail std.ui
  let none = store.Layer { }
  if rail.shellindex >= ui.count || rail.bodyindex >= ui.count then return none
  let shell = ui.els[rail.shellindex].node
  let body = ui.els[rail.bodyindex].node
  var split = 0
  var start = 0
  for j in 0..f.drawn {
    let r = ref f.rows[j]
    let n = ref r.tree.node
    if n.kind == scene.Canvas || n.kind == scene.Surface || n.paint == scene.EffectPaint || n.paint == scene.BackdropPaint then return none
    if r.slot != scene.host.own || n.kind != scene.Group then continue
    if n.id == shell then split = j
    if n.id == body then start = j - 1
  }
  if split <= 0 || start <= split || start + 2 >= f.drawn then return none
  let r = ref f.rows[start]
  let c = ref f.rows[start + 1]
  let n = ref r.tree.node
  if n.kind != scene.Box || n.paint != scene.ColorPaint || r.dim || n.flags & (scene.NODE_SELECTABLE | scene.NODE_PIXEL_SHADOW) != 0 || n.color >> 48 != 0x3C00 || r.fade != 0 || n.blur != 0 || n.border != 0 || r.clip.round != 0 then return none
  if c.x != r.x || c.y != r.y || c.tree.node.w != n.w || c.tree.node.h != n.h then return none
  let x = f32 r.x
  let y = f32 r.y
  if n.w <= 0 || n.h <= 0 || n.w > s.w || n.h > s.h || r.x != float (int x) || r.y != float (int y) || n.w != f32 (int n.w) || n.h != f32 (int n.h) then return none
  if r.clip.x0 != 0 || r.clip.y0 != 0 || r.clip.x1 != s.w || r.clip.y1 != s.h then return none
  var end = start + 2
  while end < f.drawn && f.rows[end].tree.depth > c.tree.depth { end = end + 1 }
  for j in 0..f.scopen {
    let scope = ref f.scopes[j]
    if scope.first < end && scope.end > start || scope.first < split && scope.end > split then return none
  }
  let old = ref scene.host.snapshots[(f.id + 1) % 2].frame
  let prev = store.layer
  let prior = prev.id == old.id && prev.split == split && prev.sw == int s.w && prev.sh == int s.h && old.drawn >= end
  let dx = if prior then x - prev.x else 0
  if x + n.w <= 0 || x >= s.w || y < 0 || y + n.h > s.h then return none
  let covered = (prev.seedx >= 0 || x <= prev.seedx) && (prev.seedx + n.w <= s.w || x >= prev.seedx)
  let reuse = prior && covered && prev.start == start && prev.end == end && prev.w == int n.w && prev.h == int n.h && translated f old start end dx 0 true
  let base = prior && stationary f old split
  store.Layer { id = f.id, split = split, sw = int s.w, sh = int s.h, base = base, overlay = edges g f s split start, seedx = (if reuse then prev.seedx else x), start = start, end = end, x = x, y = y, w = int n.w, h = int n.h, reuse = reuse }
}

-- A single tile over a solid rail can carry its shadows along with
-- its contents. Paint the shadow tails beyond the viewport once, then
-- resolve a moving slice of that texture. All input uses today's tree.
const PAD f32 = 256

fn emptybox n ref std.scene.Node -> bool = n.kind == std.scene.Box && n.w == 0 && n.h == 0 && n.flags & std.scene.NODE_PIXEL_SHADOW == 0

-- A zero pad uses the normal viewport. A padded frame can either
-- start a new image or reuse a slice of the preceding one.
type Slide = rec pad f32, reuse bool, source f32

-- Home's narrow edge shadows can use either a blend or a picture.
-- Keep their source rectangles intact, including the blur fringe.
fn translation f ref std.scene.store.Frame, s std.paint.Screen -> Slide = {
  let none = Slide { }
  var seed = Slide { pad = PAD }
  if home.frame.count != 1 || home.rail.moving == home.frame.NONE || home.rail.transition || home.rail.overview () || home.dialog () then return none
  if f.drawn < 3 || f.backdrops != 0 || std.scene.selection.anchor != std.scene.selection.head || s.w > 2048 || s.h > 2048 then return none
  for i in 0..2 {
    let r = ref f.rows[i]
    let n = ref r.tree.node
    if n.kind != std.scene.Box || n.paint != std.scene.ColorPaint || n.blur != 0 || n.border != 0 || n.flags & std.scene.NODE_PIXEL_SHADOW != 0 then return none
    if r.x != 0 || r.y != 0 || n.w != s.w || n.h != s.h then return none
    if r.clip.round != 0 || r.clip.x0 != 0 || r.clip.y0 != 0 || r.clip.x1 != s.w || r.clip.y1 != s.h then return none
    for k in 0..4 { if n.radii[k] != 0 then return none }
  }
  for i in 2..f.drawn {
    let r = ref f.rows[i]
    let n = ref r.tree.node
    if n.kind == std.scene.Canvas || n.kind == std.scene.Cell || n.kind == std.scene.Surface || n.paint == std.scene.EffectPaint || n.paint == std.scene.BackdropPaint then return none
    if n.kind != std.scene.Group && !emptybox n && (r.x < 1 || r.x + float n.w >= float s.w) then seed = none
  }
  for i in 0..f.scopen {
    let sc = ref f.scopes[i]
    if sc.end != sc.first + 2 || sc.end > f.drawn || sc.forced then return none
    if sc.px <= 0 || sc.px + sc.pw >= int s.w then seed = none
    let child = ref f.rows[sc.first + 1].tree.node
    if child.kind != std.scene.Box || child.paint != std.scene.ColorPaint || !sc.direct && !sc.used then return none
  }
  let old = ref std.scene.host.snapshots[(f.id + 1) % 2].frame
  if scene.translatedid != old.id || old.id == 0 || old.drawn != f.drawn || f.scopen != old.scopen then return seed
  for i in 0..f.scopen {
    let a = f.scopes[i]
    let b = old.scopes[i]
    if a.first != b.first || a.end != b.end || a.blend != b.blend || a.fade != b.fade || a.direct != b.direct then return seed
  }
  let row, _ = std.scene.store.occlusion f s 0
  if row < 2 || row >= old.drawn then return none
  let dx = f32 (f.rows[row].x - old.rows[row].x)
  let source = scene.sourcex - dx
  if source < 0 || source > 2 * PAD || dx != f32 (int dx) then return seed
  if !translated f old 0 2 0 s.w true || !translated f old 2 f.drawn dx s.w true then return seed
  Slide { pad = PAD, reuse = true, source = source }
}

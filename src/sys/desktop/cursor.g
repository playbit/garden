-- Garden, arrow-top 5 (Figma 140:199352). Quadratic segments from the
-- 2x export, in scene units relative to the hot spot at (5, 5) in the
-- 28 x 40 frame. The white path includes the one-unit outside stroke.
fn border -> std.outline.Path = {
  use std.outline
  var p = outline.Path { }
  assert outline.move p outline.Point { 0.715, -1.048 }
  assert outline.line p outline.Point { 9.374, 7.61 }
  assert outline.quad p outline.Point { 9.799, 8.061 } outline.Point { 9.785, 8.628 }
  assert outline.quad p outline.Point { 9.766, 9.171 } outline.Point { 9.396, 9.569 }
  assert outline.quad p outline.Point { 9.005, 9.981 } outline.Point { 8.386, 10 }
  assert outline.line p outline.Point { 6.427, 10 }
  assert outline.line p outline.Point { 7.633, 12.923 }
  assert outline.quad p outline.Point { 7.936, 13.719 } outline.Point { 7.629, 14.454 }
  assert outline.quad p outline.Point { 7.323, 15.19 } outline.Point { 6.545, 15.535 }
  assert outline.quad p outline.Point { 5.75, 15.838 } outline.Point { 5.014, 15.532 }
  assert outline.quad p outline.Point { 4.278, 15.225 } outline.Point { 3.934, 14.447 }
  assert outline.line p outline.Point { 2.668, 11.377 }
  assert outline.line p outline.Point { 1.327, 12.562 }
  assert outline.quad p outline.Point { 0.866, 12.948 } outline.Point { 0.316, 12.911 }
  assert outline.quad p outline.Point { -0.213, 12.872 } outline.Point { -0.591, 12.502 }
  assert outline.quad p outline.Point { -0.983, 12.114 } outline.Point { -1, 11.514 }
  assert outline.line p outline.Point { -1, -0.325 }
  assert outline.quad p outline.Point { -0.993, -0.754 } outline.Point { -0.691, -1.053 }
  assert outline.quad p outline.Point { -0.396, -1.327 } outline.Point { -0.002, -1.335 }
  assert outline.quad p outline.Point { 0.409, -1.336 } outline.Point { 0.715, -1.048 }
  assert outline.close p
  p
}

fn arrow -> std.outline.Path = {
  use std.outline
  var p = outline.Path { }
  assert outline.move p outline.Point { 0, -0.108 }
  assert outline.quad p outline.Point { 0.002, -0.153 } outline.Point { 0.03, -0.18 }
  assert outline.quad p outline.Point { 0.059, -0.207 } outline.Point { 0.099, -0.208 }
  assert outline.quad p outline.Point { 0.138, -0.21 } outline.Point { 0.171, -0.179 }
  assert outline.line p outline.Point { 8.667, 8.317 }
  assert outline.quad p outline.Point { 8.791, 8.449 } outline.Point { 8.785, 8.606 }
  assert outline.quad p outline.Point { 8.779, 8.763 } outline.Point { 8.672, 8.879 }
  assert outline.quad p outline.Point { 8.565, 8.994 } outline.Point { 8.385, 9 }
  assert outline.line p outline.Point { 4.934, 9 }
  assert outline.line p outline.Point { 6.708, 13.305 }
  assert outline.quad p outline.Point { 6.86, 13.702 } outline.Point { 6.706, 14.07 }
  assert outline.quad p outline.Point { 6.553, 14.439 } outline.Point { 6.164, 14.61 }
  assert outline.quad p outline.Point { 5.767, 14.762 } outline.Point { 5.399, 14.609 }
  assert outline.quad p outline.Point { 5.03, 14.455 } outline.Point { 4.858, 14.066 }
  assert outline.line p outline.Point { 3.058, 9.698 }
  assert outline.line p outline.Point { 0.665, 11.814 }
  assert outline.quad p outline.Point { 0.531, 11.925 } outline.Point { 0.378, 11.914 }
  assert outline.quad p outline.Point { 0.225, 11.902 } outline.Point { 0.115, 11.795 }
  assert outline.quad p outline.Point { 0.005, 11.688 } outline.Point { 0, 11.514 }
  assert outline.close p
  p
}

type Cursor = rec
  curves std.paint.Texture,
  shadow std.paint.Texture,
  white std.outline.Prepared,
  black std.outline.Prepared

-- The white outline reaches from (-1, -1.34) to (9.79, 15.69).
-- Leave room for the offset and the blur on every side. Cache only
-- the shadow at the largest UI scale, then filter it down with image.
const SCALE int = HALVES_MAX / 2

const WIDTH int = 19
const HEIGHT int = 25
const ORIGIN f32 = 5

-- The Figma reference at 2x has a two-pixel drop and a Gaussian
-- deviation of about 1.7 pixels. Blur the 40% black silhouette once
-- along each axis using the backdrop shader.
fn shadow g ref std.wgpu.Gpu, group std.wgpu.BindGroup, bounds std.outline.Bounds -> std.paint.Texture = {
  use std.paint
  let w = u32 (WIDTH * SCALE)
  let h = u32 (HEIGHT * SCALE)
  let screen = paint.Screen { f32 w, f32 h, f32 SCALE }
  let clip = paint.Clip { 0, 0, f32 WIDTH, f32 HEIGHT, 0 }
  var none = arr 1 paint.Round
  let mask = paint.target g w h
  let temp = paint.target g w h
  paint.begin g screen none[0..0]
  paint.contour clip ORIGIN (ORIGIN + 1) bounds 0x3666000000000000 group 0 0
  paint.part g mask.view
  let blur = paint.pipeline g paint.BACKDROP "blur"
  for axis in 0..2 {
    paint.begin g screen none[0..0]
    var params = arr 4 f32
    params[axis] = 1
    params[2] = 0.85 * f32 SCALE
    params[3] = f32 (int (paint.REACH * params[2]) + 1)
    paint.shade blur params
    let source = if axis == 0 then mask.group else temp.group
    assert paint.quad clip { w = clip.x1, h = clip.y1 } { limx1 = screen.w, limy1 = screen.h } source
    paint.part g (if axis == 0 then temp.view else mask.view)
  }
  std.wgpu.render_pipeline.release g blur
  paint.release g temp
  mask
}

-- Both outlines share one texture at every scale.
fn prepare g ref std.wgpu.Gpu -> Cursor = {
  use std.outline
  var bytes = arr 4096 byte
  var rim = border ()
  var fill = arrow ()
  let white = try outline.prepare rim bytes 0
  let black = try outline.prepare fill bytes white.end
  let rows = (black.end + outline.WIDTH - 1) / outline.WIDTH
  let curves = std.paint.picture g (u32 outline.WIDTH) (u32 rows) std.wgpu.FORMAT_RGBA8UNORM bytes[0..rows * outline.WIDTH * 4]
  let shade = shadow g curves.group white.bounds
  Cursor { curves, shade, white, black }
}

const QUADS int = 3

fn draw c ref Cursor, clip std.paint.Clip, x f32, y f32 = {
  use std.paint
  let group = c.curves.group
  let src = paint.Source { 0, 0, f32 (WIDTH * SCALE), f32 (HEIGHT * SCALE) }
  paint.image clip { x = x - ORIGIN, y = y - ORIGIN, w = f32 WIDTH, h = f32 HEIGHT } src c.shadow.group paint.FLAG_ENCODED
  paint.contour clip x y c.white.bounds 0x3C003C003C003C00 group 0 0
  paint.contour clip x y c.black.bounds 0x3C00000000000000 group 0 (u32 c.black.first)
}

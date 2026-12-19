-- Home v2, 100:120609. The 1536 x 1024 picture and a strip of
-- two-pixel-per-unit controls share one straight Display P3 image.
const DESKTOP str = blob "7MyYPgzYoAWAPbjuKdyJhCsSRwxcndN8XkEFoqUp77aw"

const W int = 1536
const H int = 1024

global sheet std.ui.image.Image

fn asset -> std.ui.Asset = {
  let object = try memcreate DESKTOP.len
  let bytes = try map object
  std.blit bytes[0..DESKTOP.len] DESKTOP
  let hash = sha256 DESKTOP
  sheet = std.ui.image.Image { hash, W, H + 48 }
  let descriptor = std.scene.Resource { kind = std.scene.ImageResource, format = std.scene.FORMAT_RGBA8, w = u32 W, h = u32 (H + 48), size = u64 DESKTOP.len, hash = hash }
  std.ui.Asset { descriptor, object }
}

fn wallpaper w int, h int = {
  if h <= 0 || w <= 0 then return
  let sw = look.max 1 (look.min W (H * w / h))
  let sh = look.max 1 (look.min H (W * h / w))
  std.ui.image.region sheet ((W - sw) / 2) ((H - sh) / 2) sw sh w h
}

-- The two 48px button masks start at 0 for the active title and 288
-- for the inactive title. Figma's Linear Burn subtracts mask byte a
-- from gray b (203 or 236). The atlas stores black with alpha
-- 1 - linear(b - a) / linear(b) for ordinary linear source-over.
fn closebutton active bool = std.ui.image.region sheet (if active then 0 else 288) H 48 48 24 24

-- The collapse masks follow at 384 and 432, then the hovered square
-- and collapse glyphs from Garden 162:200754.
fn sizebutton active bool, collapse bool, hot bool = {
  let square = if hot then 480 else if active then 48 else 336
  let bar = if hot then 528 else if active then 384 else 432
  std.ui.image.region sheet (if collapse then bar else square) H 48 48 24 24
}

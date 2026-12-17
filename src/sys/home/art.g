-- Home v2, 100:120609. The 1536 x 1024 picture and a strip of
-- two-pixel-per-unit controls share one straight Display P3 image.
const DESKTOP str = blob "Bhi8duytS3j32CYT9tDaMVfB4bni6xVAucg8AKcw9uEa"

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

fn icon x int, size int = std.ui.image.region sheet (2 * x) H (2 * size) (2 * size) size size

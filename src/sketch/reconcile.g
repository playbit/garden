-- Only the packaged version of Sketch knows this encoding. The owner
-- starts a blank page with just the common session prefix.
const MAX int = file.HEADER + drawing.LIMIT * file.SEGMENT

fn valid bytes str, entry arr 32 byte -> bool = {
  use std.session
  if bytes.len < session.SIZE || bytes[0] != session.VERSION || !std.ap.equal bytes[1..session.SIZE] entry then return false
  if bytes.len == session.SIZE then return true
  if bytes.len > MAX || bytes[session.SIZE] != file.VERSION || (bytes.len - file.HEADER) % file.SEGMENT != 0 then return false
  for i in 0..count bytes { if !drawing.valid (segment bytes i) then return false }
  true
}

fn count bytes str -> int = if bytes.len <= file.HEADER then 0 else (bytes.len - file.HEADER) / file.SEGMENT

fn segment bytes str, i int -> drawing.Stroke = {
  let start = file.HEADER + file.SEGMENT * i
  try decode drawing.Stroke bytes[start..start + file.SEGMENT]
}

-- Bound work even for two full pages. Mark 8 by 8 tiles touched by
-- each expanded line box. False positives go to review. The eraser
-- writes white and needs the same protection as any other ink.
fn mark tiles ref arr 64 u64, s drawing.Stroke, check bool -> bool = {
  use std.ui
  let r = int s.radius
  let x = ui.max 0 (ui.min (int s.x) (int s.x1) - r) / 8
  let y = ui.max 0 (ui.min (int s.y) (int s.y1) - r) / 8
  let last = ui.min (drawing.SIDE - 1) (ui.max (int s.x) (int s.x1) + r) / 8
  let end = ui.min (drawing.SIDE - 1) (ui.max (int s.y) (int s.y1) + r) / 8
  let mask = 18446744073709551615 << u64 x & 18446744073709551615 >> u64 (63 - last)
  for j in y..end + 1 {
    if check then { if tiles[j] & mask != 0 then return false } else tiles[j] = tiles[j] | mask
  }
  true
}

-- The caller supplies a proven common ancestor and both validated
-- saves in stable resolver order. Never infer ancestry from a prefix.
fn combine base str, left str, right str, entry arr 32 byte -> buffer byte = {
  var result = buffer byte
  if !valid base entry || base.len > left.len || base.len > right.len then return result
  if !std.ap.equal base left[0..base.len] || !std.ap.equal base right[0..base.len] then return result
  let n = count base
  if count left == n || count right == n then {
    for b in if count left == n then right else left { push result b }
    return result
  }
  if count left + count right - n > drawing.LIMIT then return result
  var tiles = arr 64 u64
  for i in n..count left { let _ = mark (ref tiles) (segment left i) false }
  for i in n..count right { if !mark (ref tiles) (segment right i) true then return result }
  for b in left { push result b }
  for b in right[file.HEADER + n * file.SEGMENT..right.len] { push result b }
  result
}

-- Use the mounted Sketch palette and the same rasterizer as the open
-- drawing. The pair is a single image, left above right in memory.
-- The display owner runs in this cell. Even a full page of
-- maximum-width diagonals must leave input and frames runnable.
fn preview left str, right str -> opt cap Memory = {
  if let memory = memcreate (client.BYTES * 2) then if let pixels = map memory then {
    client.mounted = true
    for i in 0..2 {
      let bytes = if i == 0 then left else right
      for j in 0..client.BYTES { client.pixels[j] = 255 }
      for j in 0..count bytes {
        if j % 8 == 0 then yield ()
        client.paint (segment bytes j)
      }
      std.blit pixels[i * client.BYTES..(i + 1) * client.BYTES] client.pixels
    }
    return Some (clone memory)
  }
  None
}

fn dots s drawing.Stroke, offset int, gap int -> arr drawing.Stroke = {
  var out = buffer drawing.Stroke
  if s.x == s.x1 && s.y == s.y1 then {
    push out s
    return copy out[0..out.len]
  }
  let dx = int s.x1 - int s.x
  let dy = int s.y1 - int s.y
  let n = if dx < 0 then -dx else dx
  let ny = if dy < 0 then -dy else dy
  let steps = if n > ny then n else ny
  for i in 1..steps + 1 {
    if (offset + i) % gap == 0 then {
      let x = u16 (int s.x + dx * i / steps)
      let y = u16 (int s.y + dy * i / steps)
      push out drawing.Stroke { x = x, y = y, x1 = x, y1 = y, radius = s.radius, ink = s.ink }
    }
  }
  copy out[0..out.len]
}

fn pair s drawing.Stroke, offset int, gap int -> arr drawing.Stroke = {
  var out = buffer drawing.Stroke
  for i in 0..2 {
    let shift = if i == 0 then -2 else 2
    let y = u16 (client.clamp (int s.y + shift))
    let y1 = u16 (client.clamp (int s.y1 + shift))
    push out drawing.Stroke { s.x, y, s.x1, y1, s.radius, s.ink }
  }
  copy out[0..out.len]
}

-- Sketch input. s is drawing.Stroke { x u16, y u16, x1 u16, y1 u16, radius byte, ink byte }.
-- Keep ink and radius. Press = zero-length s. Each move goes from x,y to x1,y1.
-- n = max(abs(dx),abs(dy)). Interpolate with signed integer division toward zero.
-- offset = total steps BEFORE this event. gap is positive. Paper 0 through drawing.SIDE - 1.
-- For one dot at (x,y) emit drawing.Stroke { x, y, x, y, s.radius, s.ink }. Preserve both endpoints explicitly.
-- Push the original only for a tap. For moves emit dots at steps i from 1 through n when (offset+i)%gap==0. Convert to u16 AFTER adding signed deltas to the int origin.
-- For two parallel copies shift both y coordinates by -2 then +2. Clamp in int to 0..drawing.SIDE-1 before u16 conversion.
fn rail s drawing.Stroke, offset int, gap int -> arr drawing.Stroke = {
  var out = buffer drawing.Stroke
  push out s
  copy out[0..out.len]
}

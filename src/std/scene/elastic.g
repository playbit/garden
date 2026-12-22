-- Pull past a scroll limit, in display units. Sampled on macOS 27.2:
-- _NSElasticDeltaForReboundDelta and its inverse have slopes 1/20 and
-- 20. _NSElasticDeltaForTimeDelta takes the velocity of the viewport,
-- opposite to the motion of the content used here.
const RESISTANCE f32 = 20

type Band = rec
  shift f32,
  start f32,
  speed f32,
  released opt MonoTime

fn pull excess f32, span f32 -> Band = {
  let limit = span / 2
  Band { shift = paint.high (-limit) (paint.low limit (excess / RESISTANCE)) }
}

fn release b ref Band, speed f32, span f32 = {
  if b.shift == 0 then return
  b.start = b.shift
  b.speed = paint.high (-span * 20) (paint.low (span * 20) speed)
  b.released = Some (monotime ())
}

-- Sample from lift so a missed frame never slows the return. Stop on
-- reaching the edge or once the remaining motion is subpixel.
fn advance b ref Band, now MonoTime = {
  if let t = b.released then {
    let seconds = float (now - t) / float 1000ms
    let next = f32 ((float b.start + 0.31 * float b.speed * seconds) * math.exp (-12.5 * seconds))
    if next * b.start <= 0 || next > -0.1 && next < 0.1 && seconds >= 0.08 then {
      b.shift = 0
      b.released = None
    } else b.shift = next
  }
}

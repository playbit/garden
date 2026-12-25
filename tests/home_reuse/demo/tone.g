-- A color, each channel 0 through 255.
type Tone = rec r int, g int, b int

-- The channel t of 255 of the way from a to b, to the nearest whole number.
fn between a int, b int, t int -> int = (a * (255 - t) + b * t + 127) / 255

-- The channel a with t of 255 parts of b added, at most 255.
fn glow a int, b int, t int -> int = {
  let n = a + b * t / 255
  if n > 255 then 255 else n
}

-- The color of a fade at t.
fn fade start Tone, end Tone, t int -> Tone = start

-- std.fx: the catalog of effects (docs/ui_plan.md 3.7). An effect is a
-- paint: a node names one by its number, with four numbers and a seed
-- (cell/scene.h, SCENE_PAINT_EFFECT), and its shape is filled with what
-- the entry makes of the node's color. An entry is a fragment stage,
-- fx, in a file of its own, which the painter's shader goes before
-- (std.paint.pipeline); what its four numbers may be (valid); whether
-- it changes with time (animates); and its packer (pack), which makes
-- of the numbers, the seed and the scene's time, its tick and how long
-- a tick is, the four numbers the stage reads. The stage is a function
-- of the pixel and those four, so a frame is a function of its tick.
--
--     if !std.fx.valid effect numbers then ...refuse...
--     std.paint.shade (std.fx.pipeline g effect) (std.fx.pack effect numbers seed tick unit)
--     ...the shape's draws...
--     std.paint.shade (std.wgpu.RenderPipeline { }) (arr 4 f32)

-- One past the last of the catalog's numbers (cell/scene.h,
-- SCENE_EFFECT_*; std.scene.EFFECT_SHIMMER).
const EFFECTS int = 2

-- The shimmer's stage. The WGSL is src/std/fx/shimmer.wgsl: the fill is
-- the shape's color at low of its alpha, rising in a straight line to
-- high at a band's middle from a quarter of a wavelength either side.
-- Where a pixel is in its wavelength is its x in units over the wave's
-- length, less how far the wave has come.
const SHIMMER_STAGE str = blob "H3wwoM4H9iqq1B7AdV6Q2mJFSUoe54ai5HaDHtw4Ubmr"

-- The shimmer's numbers: how many seconds a wavelength takes to pass,
-- the wave's length in units, and the part of its alpha the color is
-- drawn at between bands and at a band's middle.
const PERIOD int = 0

const WAVE int = 1
const LOW int = 2
const HIGH int = 3

-- The least and the most seconds a wavelength may take, and the
-- shortest and the longest wave, in units.
const PERIOD_MIN f32 = 0.125

const PERIOD_MAX f32 = 64
const WAVE_MIN f32 = 1
const WAVE_MAX f32 = 65536

-- Each entry's pipeline, once it was drawn; the zero pipeline until.
global pipelines arr EFFECTS wgpu.RenderPipeline

-- Whether effect is an entry and n are numbers it may have. A NaN is no
-- number of any entry, comparing false.
fn valid effect u32, n arr 4 f32 -> bool = effect == scene.EFFECT_SHIMMER && n[PERIOD] >= PERIOD_MIN && n[PERIOD] <= PERIOD_MAX && n[WAVE] >= WAVE_MIN && n[WAVE] <= WAVE_MAX && n[LOW] >= 0 && n[LOW] <= 1 && n[HIGH] >= 0 && n[HIGH] <= 1

-- Whether a shape of the effect looks another way at another time: a
-- shimmer whose bands are as what is between them does not, and so
-- keeps no display ticking.
fn animates effect u32, n arr 4 f32 -> bool = effect == scene.EFFECT_SHIMMER && n[LOW] != n[HIGH]

-- What the entry's stage reads at the scene's tick, a tick being unit
-- seconds. A shimmer: how far the wave has come, as the part of a
-- wavelength past a whole number of them, then the wave's length, low
-- and high. A wavelength passes in a whole number of ticks, the nearest
-- to its period and one at least, and how far the wave has come is the
-- tick's place among those: the frames of a shimmer are that many and
-- no more however long it runs, where a period that is no whole number
-- of ticks would bring the wave a little further on each time round. A
-- band's middle is at x 0 when a period begins, and seed 2^32ths of a
-- wavelength on for a seed.
fn pack effect u32, n arr 4 f32, seed u32, tick u64, unit float -> arr 4 f32 = {
  assert effect == scene.EFFECT_SHIMMER
  var ticks = u64 (float n[PERIOD] / unit + 0.5)
  if ticks == 0 then ticks = 1
  let turns = float (tick % ticks) / float ticks + float seed / 4294967296.0
  var packed = arr 4 f32
  packed[0] = f32 (turns - float (int turns))
  packed[1] = n[WAVE]
  packed[2] = n[LOW]
  packed[3] = n[HIGH]
  packed
}

-- The entry's pipeline, built the first time it is asked for, after
-- std.paint.start.
fn pipeline g ref wgpu.Gpu, effect u32 -> wgpu.RenderPipeline = {
  assert effect == scene.EFFECT_SHIMMER
  if pipelines[int effect].id == 0 then pipelines[int effect] = paint.pipeline g SHIMMER_STAGE "fx"
  pipelines[int effect]
}

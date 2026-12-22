-- Exercise the physical Display for one minute. The two orbiting discs
-- reuse tests.framebuffer. The word at top left checks orientation and
-- a mint trail makes the touch-to-pixel transform visible while dragging.
fn main boot rchan framebuffer.Boot = {
  use std.display
  let shown = display.frames framebuffer.Shown
  let records = std.input.events sys.InputRecord
  let dm = try recv boot
  assert dm.kind == u32 sys.BootDisplay
  assert dm.display
  let im = try recv boot
  assert im.kind == u32 sys.BootInput
  assert im.input
  let m = try display.info framebuffer.Mode dm.display
  let a = try display.map dm.display 0
  let b = try display.map dm.display 1
  print "panel: " m.w "x" m.h ", pitch " m.pitch "\n"
  var finger = Finger { }
  let start = cpuTicks ()
  let hz = cpuHz ()
  var f = 0
  while cpuTicks () - start < hz * 60 {
    if f % 2 == 0 then draw a m f finger else draw b m f finger
    let n = try display.present dm.display (f % 2)
    var ready = false
    while !ready {
      select {
        recv shown msg => {
          let s = try msg
          assert s.frame == u64 n
          ready = true
        }
        recv records msg => {
          let r = try msg
          if r.kind == sys.Button then {
            finger.down = r.value != 0
            framebuffer.say r
          }
          if finger.down && (r.kind == sys.Move || r.kind == sys.Button) then {
            finger.x = int r.x
            finger.y = int r.y
          }
        }
      }
    }
    f = f + 1
    if f == 1 then print "panel: first frame presented\n"
  }
  print "panel: " f " frames presented\n"
  exit 0
}

type Point = rec x int, y int, radius int

type Finger = rec
  down bool,
  x int,
  y int,
  trail arr 24 Point

fn draw p view byte, m framebuffer.Mode, f int, finger ref Finger = {
  framebuffer.paint p m f
  if m.w >= 320 && m.h >= 100 then {
    for i in 0..7 {
      for j in 0..35 {
        if LOGO[i * 35 + j] == 35 then framebuffer.disc p m (32 + 7 * j) (32 + 7 * i) 3 215 255 158
      }
    }
  }
  if finger.down then finger.trail[f % 24] = Point { finger.x, finger.y, 36 }
  for i in 0..24 {
    let k = (f + 1 + i) % 24
    let t = finger.trail[k]
    if t.radius > 0 then {
      framebuffer.disc p m t.x t.y t.radius 215 255 158
      finger.trail[k].radius = t.radius - 2
    }
  }
}

const LOGO str = ".###...###..####..####..#####.#...##...#.#...#.#...#.#...#.#.....##..##.....#...#.#...#.#...#.#.....##..##.###.#####.####..#...#.####..#.#.##...#.#...#.#.#...#...#.#.....#..###...#.#...#.#..#..#...#.#.....#..##.###..#...#.#...#.####..#####.#...#"

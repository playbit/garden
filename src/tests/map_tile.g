-- Invert the three color channels of a 256 by 256 RGBA tile in place.
-- Time just the passes. Check every result outside the timed section.
const PIXELS int = 65536

const PASSES int = 65
const MASK u32 = 0x00FFFFFF

fn bytes b view byte -> int = {
  let start = cpuTicks ()
  for _ in 0..PASSES {
    for i in 0..PIXELS {
      let off = i * 4
      store b off (load u32 b off ^ MASK)
    }
  }
  cpuTicks () - start
}

fn typed p view u32 -> int = {
  let start = cpuTicks ()
  for _ in 0..PASSES { for i in 0..p.len { p[i] = p[i] ^ MASK } }
  cpuTicks () - start
}

global local arr PIXELS u32

fn private -> int = {
  let start = cpuTicks ()
  for _ in 0..PASSES { for i in 0..local.len { local[i] = local[i] ^ MASK } }
  cpuTicks () - start
}

fn main = {
  let m = try memcreate (PIXELS * 4)
  let b = try map m
  let pixels = try map u32 m
  assert pixels.len == PIXELS
  for i in 0..PIXELS {
    pixels[i] = u32 i
    local[i] = u32 i
  }
  let a = bytes b
  for i in 0..PIXELS { assert pixels[i] == u32 i ^ MASK }
  let c = typed pixels
  let d = private ()
  for i in 0..PIXELS {
    assert pixels[i] == u32 i
    assert local[i] == u32 i ^ MASK
  }
  print "map_tile: " (cpuHz ()) " Hz, ticks byte " a " typed " c " private " d "\n"
}

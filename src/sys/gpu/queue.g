-- The host ring and each client queue use the same frame layout (cell/gpu.h).
-- Counts in a note or ring header are byte counts modulo 2^32.
fn used head u32, tail u32 -> int = (int head - int tail + std.wgpu.WRAP) % std.wgpu.WRAP

fn advance count u32, n int -> u32 = u32 ((int count + n) % std.wgpu.WRAP)

-- Return the occupied byte count and a private header, zero when empty,
-- or -1 for a malformed queue. Read the shared header once before using
-- its size. A writer owns its bytes even while we are reading them.
fn read q str, head u32, tail u32, dst view byte -> int, std.wgpu.Frame = {
  use std.wgpu
  let n = used head tail
  if n > wgpu.QUEUE || (head | tail) % 8 != 0 then return -1, wgpu.Frame { }
  if n == 0 then return 0, wgpu.Frame { }
  let word = std.atomic.load u64 q (int tail % wgpu.QUEUE)
  let f = wgpu.Frame { size = u32 (word & 0xffffffff), kind = u16 (word >> 32 & 65535), stream = u16 (word >> 48) }
  let size = int f.size
  let occupied = 8 + wgpu.pad8 size
  if size > wgpu.FRAME_MAX || size > dst.len || occupied > n then return -1, wgpu.Frame { }
  let pos = (int tail + 8) % wgpu.QUEUE
  let first = if size < wgpu.QUEUE - pos then size else wgpu.QUEUE - pos
  std.blit dst[0..first] q[pos..pos + first]
  if first < size then std.blit dst[first..size] q[0..size - first]
  return occupied, f
}

-- Return the byte count written, zero for a full queue or -1 for bad
-- indices. Publish the new head only after this function returns.
fn put q view byte, head u32, tail u32, f std.wgpu.Frame, bytes str -> int = {
  use std.wgpu
  let n = used head tail
  if n > wgpu.QUEUE || (head | tail) % 8 != 0 || int f.size != bytes.len || bytes.len > wgpu.FRAME_MAX then return -1
  let occupied = 8 + wgpu.pad8 bytes.len
  if wgpu.QUEUE - n < occupied then return 0
  store q (int head % wgpu.QUEUE) f
  wgpu.into q (int head + 8) bytes
  wgpu.into q (int head + 8 + bytes.len) "\0\0\0\0\0\0\0"[0..occupied - 8 - bytes.len]
  occupied
}

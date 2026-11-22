-- tests.wgpubench: the wgpu library's numbers (docs/m7.md 8, acceptance
-- 5; docs/measurements/m7-a2-std.wgpu.md), a client of the gpu cell. An
-- empty submit, a command buffer with no command, and its work-done
-- answer, ROUNDS times back to back and ROUNDS times with a pause of
-- PAUSE_US between, which is longer than the gpu cell and vzrun spin
-- before they sleep (GPU_SPIN_NS); then 16 MiB written into a buffer
-- and its work done, and 16 MiB mapped for reading after a copy, three
-- times each, in MiB a second, every byte of the read checked.
-- ./run.sh gpu=0 _build/apps/gpu.bin _build/tests/wgpubench.g.bin
-- run: wgpubench: an empty submit and its work done, back to back: <ns> ns a round trip, 1000 rounds
-- run: wgpubench: the same with 200 us between: <ns> ns a round trip, 1000 rounds
-- run: wgpubench: 16 MiB written: <ms> ms, <MiB/s> MiB/s (three lines)
-- run: wgpubench: 16 MiB mapped and read: <ms> ms, <MiB/s> MiB/s, every byte right (three lines)
-- run: wgpubench: no error from the device; ok

const ROUNDS int = 1000
const PAUSE_US int = 200
const SIZE int = 16777216

fn main = std.wgpu.run { g => bench g }

fn bench g ref std.wgpu.Gpu = {
  let freq = hz ()
  if freq == 0 then fail "CNTFRQ_EL0 is zero"
  let adapter = try std.wgpu.requestadapter g
  if adapter.backend == std.wgpu.BACKEND_NULL then fail "on Dawn's Null backend, which runs nothing and keeps no contents, there is nothing to time: run it without wgpu=null"
  let dev = try std.wgpu.adapter.requestdevice g adapter
  let queue = std.wgpu.device.getqueue g dev
  for i in 0..10 { empty g dev queue }
  var t = ticks ()
  for i in 0..ROUNDS { empty g dev queue }
  print "wgpubench: an empty submit and its work done, back to back: " (ns (ticks () - t) freq / ROUNDS) " ns a round trip, " ROUNDS " rounds\n"
  var spent = 0
  for i in 0..ROUNDS {
    let p = ticks ()
    while ns (ticks () - p) freq < PAUSE_US * 1000 { }
    let s = ticks ()
    empty g dev queue
    spent = spent + (ticks () - s)
  }
  print "wgpubench: the same with " PAUSE_US " us between: " (ns spent freq / ROUNDS) " ns a round trip, " ROUNDS " rounds\n"
  let bytes = u64 SIZE
  let storage = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { bytes, std.wgpu.BUFFER_STORAGE + std.wgpu.BUFFER_COPY_SRC + std.wgpu.BUFFER_COPY_DST }
  let readback = std.wgpu.device.createbuffer g dev std.wgpu.BufferDescriptor { bytes, std.wgpu.BUFFER_MAP_READ + std.wgpu.BUFFER_COPY_DST }
  let inmem = try memcreate SIZE
  let data = try map inmem
  for i in 0..SIZE / 4 { store data (i * 4) (u32 (i * 7 + 3)) }
  let outmem = try memcreate SIZE
  let out = try map outmem
  for k in 0..3 {
    t = ticks ()
    std.wgpu.queue.writebuffer g queue storage 0 data
    if !std.wgpu.queue.onsubmittedworkdone g queue then fail "the write's work done"
    rate "written" (ticks () - t) freq "\n"
  }
  for k in 0..3 {
    let encoder = std.wgpu.device.createcommandencoder g dev
    std.wgpu.commandencoder.copybuffertobuffer g encoder storage 0 readback 0 bytes
    let commands = std.wgpu.commandencoder.finish g encoder
    std.wgpu.queue.submit g queue commands
    if !std.wgpu.queue.onsubmittedworkdone g queue then fail "the copy's work done"
    std.wgpu.commandbuffer.release g commands
    std.wgpu.commandencoder.release g encoder
    for i in 0..SIZE / 4 { store out (i * 4) (u32 0) }
    t = ticks ()
    if !std.wgpu.buffer.mapasync g readback std.wgpu.MAP_READ 0 bytes out then fail "the readback buffer was not mapped"
    let took = ticks () - t
    std.wgpu.buffer.unmap g readback
    var wrong = 0
    for i in 0..SIZE / 4 { if int (load u32 out (i * 4)) != i * 7 + 3 then wrong = wrong + 1 }
    if wrong != 0 then {
      print "wgpubench: FAILED: " wrong " numbers of the read WRONG\n"
      exit 1
    }
    rate "mapped and read" took freq ", every byte right\n"
  }
  std.wgpu.buffer.release g readback
  std.wgpu.buffer.release g storage
  if !std.wgpu.queue.onsubmittedworkdone g queue then fail "the work done after the releases"
  var errors = 0
  var more = true
  while more {
    select {
      recv g.events e => {
        print "wgpubench: "
        std.wgpu.say e
        errors = errors + 1
      }
      default => { more = false }
    }
  }
  if errors != 0 then {
    print "wgpubench: FAILED: the device said " errors " things\n"
    exit 1
  }
  std.wgpu.queue.release g queue
  std.wgpu.device.release g dev
  std.wgpu.adapter.release g adapter
  print "wgpubench: no error from the device; ok\n"
}

-- A command buffer with no command, submitted, and its work done.
fn empty g ref std.wgpu.Gpu, dev std.wgpu.Device, queue std.wgpu.Queue = {
  let encoder = std.wgpu.device.createcommandencoder g dev
  let commands = std.wgpu.commandencoder.finish g encoder
  std.wgpu.queue.submit g queue commands
  if !std.wgpu.queue.onsubmittedworkdone g queue then fail "an empty submit's work done"
  std.wgpu.commandbuffer.release g commands
  std.wgpu.commandencoder.release g encoder
}

fn rate what str, t int, freq int, tail str = {
  let n = ns t freq
  print "wgpubench: 16 MiB " what ": " (n / 1000000) " ms, " (SIZE / 1048576 * 1000000000 / n) " MiB/s" tail
}

fn ns t int, freq int -> int = t / freq * 1000000000 + t % freq * 1000000000 / freq

fn fail what str = {
  print "wgpubench: FAILED: " what "\n"
  exit 1
}

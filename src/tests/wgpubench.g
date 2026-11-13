-- tests.wgpubench: the wgpu library's numbers (docs/m7.md 8, acceptance
-- 5; docs/measurements/m7-a2-wgpu.md), a client of the gpu cell. An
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

const ROUNDS int = 1000;
const PAUSE_US int = 200;
const SIZE int = 16777216;

fn main = wgpu.run { g => bench g; };

fn bench g ref wgpu.Gpu = {
  let freq = hz ();
  if freq == 0 then fail "CNTFRQ_EL0 is zero";
  let adapter = try wgpu.requestadapter g;
  if adapter.backend == wgpu.BACKEND_NULL then fail "on Dawn's Null backend, which runs nothing and keeps no contents, there is nothing to time: run it without wgpu=null";
  let dev = try wgpu.adapter.requestdevice g adapter;
  let queue = wgpu.device.getqueue g dev;
  for i in 0..10 { empty g dev queue; };
  var t = ticks ();
  for i in 0..ROUNDS { empty g dev queue; };
  print "wgpubench: an empty submit and its work done, back to back: " (ns (ticks () - t) freq / ROUNDS) " ns a round trip, " ROUNDS " rounds\n";
  var spent = 0;
  for i in 0..ROUNDS {
    let p = ticks ();
    while ns (ticks () - p) freq < PAUSE_US * 1000 { };
    let s = ticks ();
    empty g dev queue;
    spent = spent + (ticks () - s);
  };
  print "wgpubench: the same with " PAUSE_US " us between: " (ns spent freq / ROUNDS) " ns a round trip, " ROUNDS " rounds\n";
  let bytes = u64 SIZE;
  let storage = wgpu.device.createbuffer g dev wgpu.BufferDescriptor { bytes, wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_SRC + wgpu.BUFFER_COPY_DST };
  let readback = wgpu.device.createbuffer g dev wgpu.BufferDescriptor { bytes, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST };
  let inmem = try memcreate SIZE;
  let data = try map inmem;
  for i in 0..SIZE / 4 { store data (i * 4) (u32 (i * 7 + 3)); };
  let outmem = try memcreate SIZE;
  let out = try map outmem;
  for k in 0..3 {
    t = ticks ();
    wgpu.queue.writebuffer g queue storage 0 data;
    if !wgpu.queue.onsubmittedworkdone g queue then fail "the write's work done";
    rate "written" (ticks () - t) freq "\n";
  };
  for k in 0..3 {
    let encoder = wgpu.device.createcommandencoder g dev;
    wgpu.commandencoder.copybuffertobuffer g encoder storage 0 readback 0 bytes;
    let commands = wgpu.commandencoder.finish g encoder;
    wgpu.queue.submit g queue commands;
    if !wgpu.queue.onsubmittedworkdone g queue then fail "the copy's work done";
    wgpu.commandbuffer.release g commands;
    wgpu.commandencoder.release g encoder;
    for i in 0..SIZE / 4 { store out (i * 4) (u32 0); };
    t = ticks ();
    if !wgpu.buffer.mapasync g readback wgpu.MAP_READ 0 bytes out then fail "the readback buffer was not mapped";
    let took = ticks () - t;
    wgpu.buffer.unmap g readback;
    var wrong = 0;
    for i in 0..SIZE / 4 { if int (load u32 out (i * 4)) != i * 7 + 3 then wrong = wrong + 1; };
    if wrong != 0 then {
      print "wgpubench: FAILED: " wrong " numbers of the read WRONG\n";
      exit 1;
    };
    rate "mapped and read" took freq ", every byte right\n";
  };
  wgpu.buffer.release g readback;
  wgpu.buffer.release g storage;
  if !wgpu.queue.onsubmittedworkdone g queue then fail "the work done after the releases";
  var errors = 0;
  var more = true;
  while more {
    select {
      recv g.events e => { print "wgpubench: "; wgpu.say e; errors = errors + 1; };
      default => { more = false; };
    };
  };
  if errors != 0 then { print "wgpubench: FAILED: the device said " errors " things\n"; exit 1; };
  wgpu.queue.release g queue;
  wgpu.device.release g dev;
  wgpu.adapter.release g adapter;
  print "wgpubench: no error from the device; ok\n";
};

-- A command buffer with no command, submitted, and its work done.
fn empty g ref wgpu.Gpu, dev wgpu.Device, queue wgpu.Queue = {
  let encoder = wgpu.device.createcommandencoder g dev;
  let commands = wgpu.commandencoder.finish g encoder;
  wgpu.queue.submit g queue commands;
  if !wgpu.queue.onsubmittedworkdone g queue then fail "an empty submit's work done";
  wgpu.commandbuffer.release g commands;
  wgpu.commandencoder.release g encoder;
};

fn rate what view byte, t int, freq int, tail view byte = {
  let n = ns t freq;
  print "wgpubench: 16 MiB " what ": " (n / 1000000) " ms, " (SIZE / 1048576 * 1000000000 / n) " MiB/s" tail;
};

fn ns t int, freq int -> int = t / freq * 1000000000 + t % freq * 1000000000 / freq;
fn fail what view byte = { print "wgpubench: FAILED: " what "\n"; exit 1; };

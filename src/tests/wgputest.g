-- tests.wgputest: the test of the wgpu library (docs/m7.md 8, acceptance
-- 2, its compute part), a client of the gpu cell: Dawn's adapter and a
-- device, asked for over the wire; a WGSL compute shader made here and
-- compiled by Dawn as the cell runs; a million numbers written to a
-- buffer, squared in a compute pass, copied to a buffer mapped for
-- reading and read back, 4 MiB that come in pieces of a frame; every
-- number checked. The job is vzrun's self-test's (dawntest=metal), so
-- that its commands are the ones Dawn's own client sends for it, but for
-- the write, which goes as 12 bytes and the rest: each ends 4 bytes past
-- a multiple of 8, which its command pads.
-- ./run.sh gpu=0 _build/apps/gpu.bin _build/tests/wgputest.g.bin
-- run: wgputest: an adapter and a device over the wire in <ms> ms
-- run: wgputest: 1048576 numbers written, squared by a compute shader compiled now, and read back in <ms> ms: every one right
-- run: wgputest: no error from the device; ok

const COUNT int = 1048576;

-- data[i] * data[i], the self-test's shader to the byte, its first
-- newline too: u32 arithmetic, which wraps.
const SQUARE arr byte = "\n@group(0) @binding(0) var<storage, read_write> data: array<u32>;\n@compute @workgroup_size(64)\nfn main(@builtin(global_invocation_id) id: vec3<u32>) {\n    let i = id.x;\n    if (i < arrayLength(&data)) {\n        data[i] = data[i] * data[i];\n    }\n}\n";

fn main = wgpu.run { g => squares g; };

fn squares g ref wgpu.Gpu = {
  let freq = hz ();
  if freq == 0 then fail "CNTFRQ_EL0 is zero";
  let t0 = ticks ();
  let adapter = try wgpu.requestadapter g;
  let dev = try wgpu.adapter.requestdevice g adapter;
  print "wgputest: an adapter and a device over the wire in " (ms (ticks () - t0) freq) " ms\n";
  let t1 = ticks ();
  let bytes = u64 (COUNT * 4);
  let module = wgpu.device.createshadermodule g dev SQUARE;
  let pipeline = wgpu.device.createcomputepipeline g dev module "main";
  let storage = wgpu.device.createbuffer g dev wgpu.BufferDescriptor { bytes, wgpu.BUFFER_STORAGE + wgpu.BUFFER_COPY_SRC + wgpu.BUFFER_COPY_DST };
  let readback = wgpu.device.createbuffer g dev wgpu.BufferDescriptor { bytes, wgpu.BUFFER_MAP_READ + wgpu.BUFFER_COPY_DST };
  let queue = wgpu.device.getqueue g dev;
  let inmem = try memcreate (COUNT * 4);
  let numbers = try map inmem;
  for i in 0..COUNT { store numbers (i * 4) (u32 i); };
  wgpu.queue.writebuffer g queue storage 0 numbers[0..12];
  wgpu.queue.writebuffer g queue storage 12 numbers[12..COUNT * 4];
  let layout = wgpu.computepipeline.getbindgrouplayout g pipeline 0;
  var entries = fix 1 wgpu.BindGroupEntry;
  entries[0] = wgpu.BindGroupEntry { 0, storage, 0, bytes };
  let group = wgpu.device.createbindgroup g dev layout entries[0..1];
  let encoder = wgpu.device.createcommandencoder g dev;
  let pass = wgpu.commandencoder.begincomputepass g encoder;
  wgpu.computepass.setpipeline g pass pipeline;
  wgpu.computepass.setbindgroup g pass 0 group;
  wgpu.computepass.dispatchworkgroups g pass (u32 (COUNT / 64)) 1 1;
  wgpu.computepass.end g pass;
  wgpu.commandencoder.copybuffertobuffer g encoder storage 0 readback 0 bytes;
  let commands = wgpu.commandencoder.finish g encoder;
  wgpu.queue.submit g queue commands;
  let outmem = try memcreate (COUNT * 4);
  let out = try map outmem;
  if !wgpu.buffer.mapasync g readback wgpu.MAP_READ 0 bytes out then fail "the readback buffer was not mapped";
  var wrong = 0;
  for i in 0..COUNT { if int (load u32 out (i * 4)) != i * i % 4294967296 then wrong = wrong + 1; };
  wgpu.buffer.unmap g readback;
  print "wgputest: " COUNT " numbers written, squared by a compute shader compiled now, and read back in " (ms (ticks () - t1) freq) " ms: ";
  if wrong == 0 then print "every one right\n" else print wrong " WRONG\n";
  wgpu.commandbuffer.release g commands;
  wgpu.computepass.release g pass;
  wgpu.commandencoder.release g encoder;
  wgpu.bindgroup.release g group;
  wgpu.bindgrouplayout.release g layout;
  wgpu.buffer.release g readback;
  wgpu.buffer.release g storage;
  wgpu.computepipeline.release g pipeline;
  wgpu.shadermodule.release g module;
  if !wgpu.queue.onsubmittedworkdone g queue then fail "the work done after the releases";
  wgpu.queue.release g queue;
  wgpu.device.release g dev;
  wgpu.adapter.release g adapter;
  if g.errors != 0 then {
    print "wgputest: FAILED: the device reported " g.errors " errors\n";
    exit 1;
  };
  if wrong != 0 then exit 1;
  print "wgputest: no error from the device; ok\n";
};

fn ms t int, freq int -> int = t * 1000 / freq;
fn fail what view byte = { print "wgputest: FAILED: " what "\n"; exit 1; };

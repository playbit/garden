-- wgpu.buffer: GPUBuffer's methods.

-- BufferMapAsyncTransfer: maps size bytes of buffer from offset, and
-- returns when the map is done, true when it succeeded. Dawn's wire
-- carries a read mapping's bytes in its answer, so the mapped range,
-- GPUBuffer.getMappedRange's, is into, where they arrive; it has room for
-- size bytes. MAP_READ only: a write mapping's bytes would go back at
-- unmap, which nothing here asks for yet.
fn mapasync g ref Gpu, buffer Buffer, mode u64, offset u64, size u64, into view byte -> bool = {
  if mode != MAP_READ then fail "mapasync: a mode other than MAP_READ";
  if size > u64 into.len then fail "mapasync: a range larger than where it goes";
  room g 56;
  let future = newfuture g;
  put MapAsync { 56, CMD_BUFFER_MAP_ASYNC, buffer.id, Handle { INSTANCE, 0 }, future, mode, offset, size } 56;
  wait g future into == STATUS_SUCCESS;
};

-- BufferUnmapTransfer.
fn unmap g ref Gpu, buffer Buffer = { room g 16; put Head { 16, CMD_BUFFER_UNMAP, buffer.id } 16; };

fn release g ref Gpu, buffer Buffer = unregister g OBJ_BUFFER buffer.id;

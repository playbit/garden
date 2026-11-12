// tools/vzrun/gpuring.h: what Swift calls of tools/vzrun/gpuring.c, the
// Mac's side of the GPU ring (docs/m7.md 3; cell/gpu.h).
#ifndef VZRUN_GPURING_H
#define VZRUN_GPURING_H

#include <stdint.h>

#define GPURING_PIECES      3
#define GPURING_PIECE_BYTES 0x200000

// Reads sv's setup record, the first bytes on the GPU port: the pieces'
// guest-physical addresses into address. 0, or -1 when the bytes are not
// a setup record or the port closed.
int gpuring_read_setup(int in_fd, uint64_t address[GPURING_PIECES]);
// Serves the ring whose pieces are mapped at piece[0..2]: writes the hello,
// knocks, and answers frames until the port closes or the ring's use ends.
// in_fd and out_fd are the GPU port's pipes.
void gpuring_serve(uint8_t* piece[GPURING_PIECES], int in_fd, int out_fd);
// A tick of the screen, on vzrun's main thread: count is the screen's
// refreshes so far, which grows by more than one when the window's
// display link skipped some, and surface the one of them last said for
// the stream that has the surface, count or less. The ring's thread is
// woken when a stream waits for a tick (docs/m7.md 6).
void gpuring_tick(uint64_t count, uint64_t surface);
// The surface's size or the screen's scale changed and has settled, or
// the display went to sleep or woke, on vzrun's main thread: the stream that has the surface
// is told with a GPU_SURFACE what the surface is by then
// (garden_gpu_surface_size and garden_gpu_surface_asleep have it).
void gpuring_surface_news(void);
// The run's end, on vzrun's main thread, once the guest has stopped: the
// ring's thread serves the frames the cell left, ends every stream, the
// surface's with its line, and serves no more. Waits for that, a
// second at most. 1 when the thread has ended its serving or never began
// it, 0 when it has not in that time.
int gpuring_finish(void);

#endif

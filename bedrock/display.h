/* bedrock/display.h: the Display's frames, the "present" of docs/project.md
 * decision 2 (docs/m4.md 2): two buffers in Bedrock's memory, one present in
 * flight, a vblank that is a timer at 60 Hz, and the dump of presented
 * frames as PNG files. On the Pi, panel=1 copies each present to fb0. What a
 * Mac window shows is drawn on the window's WebGPU surface by the compositor
 * (docs/m7.md 7), which presents here only without a window, the frames
 * read back from the GPU. Every call is under Bedrock's lock or from the main
 * thread. */
#ifndef BEDROCK_DISPLAY_H
#define BEDROCK_DISPLAY_H

#include <stdbool.h>
#include <stdint.h>

struct display_mode {
    uint32_t w, h;      /* pixels */
    uint32_t pitch;     /* bytes per row of a buffer, at least w * 4 */
    uint64_t period_ns; /* the frame period */
};

/* Activate the Pi panel before the store opens. The desktop boot has a logo. */
void display_panel_open(int logo);
/* Before launching any cells, show the boot choices or restore the logo. */
void display_recovery(bool show);

/* Opens the display at 60 Hz, 1280 x 800 in memory or 1280 x 720 on the panel.
 * With frames nonzero, that many presented frames are written as PNG files and
 * their hashes printed (docs/m4.md 2, "The dump"). */
void                       display_open(uint64_t frames);
const struct display_mode* display_mode(void);
/* Buffer i, 0 or 1: SYS_BLOCK_SIZE-aligned host memory of
 * display_buffer_size() bytes, a multiple of SYS_BLOCK_SIZE, the first
 * pitch * h of them the pixels, XRGB8888. */
uint8_t* display_buffer(uint32_t i);
uint64_t display_buffer_size(void);
/* Whether a present is not on screen yet: a second one must wait. */
int  display_busy(void);
void display_cancel(void);
/* Shows buffer i at the next vblank: the number of the frame it becomes,
 * from 1. Not while busy. */
uint64_t display_present(uint32_t i);
/* The descriptor that is readable when the present is on screen. */
int64_t display_fd(void);
/* After the descriptor was readable: the frame now on screen and when,
 * CLOCK_MONOTONIC; 0 when nothing was shown. */
uint64_t display_shown(uint64_t* when_ns);
/* The last frame shown and when; 0 before the first. */
uint64_t display_frame(uint64_t* when_ns);
/* The frame presented last: its number and the buffer it was presented
 * from, which holds it until the holder draws there again; 0 and NULL
 * before the first. For the inspector (bedrock/inspect.c). */
uint64_t display_presented(const uint8_t** pixels);
/* The last shown frame as a PNG file of the share, in a simulated run, where
 * the frame after it may be presented already. false before the first. */
bool display_shot(const char* path);
/* At the end of a run: how late after their vblank the frame events were
 * read, min, mean and max, on the console
 * (docs/measurements/m4-step-8-numbers.md). */
void display_report(void);

#endif /* BEDROCK_DISPLAY_H */

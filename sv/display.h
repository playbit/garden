/* sv/display.h: the thin layer over the host's display, the "present" of
 * docs/project.md decision 2 (docs/m4.md 2). sv/display.c keeps the frames, the
 * memory display and the dumps; sv/display_drm.c is the host's device,
 * and nothing else in sv names DRM. One display, two buffers, one present
 * in flight. Every call is under sv's lock or from the main thread. */
#ifndef SV_DISPLAY_H
#define SV_DISPLAY_H

#include <stdint.h>

struct display_mode {
    uint32_t w, h;      /* pixels */
    uint32_t pitch;     /* bytes per row of a buffer, at least w * 4 */
    uint64_t period_ns; /* the frame period */
};

/* Opens the display: the host's device when it has one, else memory at
 * 60 Hz, which is the test path. With frames nonzero, that many presented
 * frames are written as PNG files and their hashes printed (docs/m4.md 2,
 * "The dump"). Terminates sv when a device that is there fails. */
void                       display_open(uint64_t frames);
const struct display_mode* display_mode(void);
/* Whether the display is the host's device rather than the one in memory. */
int display_is_device(void);
/* Buffer i, 0 or 1: SYS_BLOCK_SIZE-aligned host memory of
 * display_buffer_size() bytes, a multiple of SYS_BLOCK_SIZE, the first
 * pitch * h of them the pixels, XRGB8888. */
uint8_t* display_buffer(uint32_t i);
uint64_t display_buffer_size(void);
/* Whether a present is not on screen yet: a second one must wait. */
int display_busy(void);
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
 * before the first. For the inspector (sv/inspect.c). */
uint64_t display_presented(const uint8_t** pixels);
/* At the end of a run: how late after their vblank the frame events were
 * read, min, mean and max, on the console
 * (docs/measurements/m4-step-8-numbers.md). */
void display_report(void);

/* The host's device, for sv/display.c only. drm_display_open: 1 with the
 * device opened, its mode found and its two scanout buffers made, the
 * first on screen with a gradient; 0 when the host has no device node.
 * The scanout buffers stay the device's: the host maps them as PFNMAP
 * and cacheable, which its KVM takes as a memslot only with stage-2
 * forced write-back (FEAT_FWB), which the Cortex-A76 and the nested host
 * lack. So drm_display_present copies pitch * h bytes from src into the
 * scanout buffer i and flips to it at the next vblank, with frame as the
 * event's tag. drm_display_shown: the event read: its tag and time. */
int64_t  drm_display_open(struct display_mode* mode);
void     drm_display_present(uint32_t i, uint64_t frame, const uint8_t* src);
int64_t  drm_display_fd(void);
uint64_t drm_display_shown(uint64_t* when_ns);

#endif /* SV_DISPLAY_H */

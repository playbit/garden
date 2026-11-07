/* sv/display.h: the thin layer over the host's display, the "present" of
 * idea.md decision 2 (docs/m4.md 2). Everything DRM-specific is in
 * sv/display_drm.c; nothing else in sv names DRM. M4 step 1 opens the
 * device and puts the first frame up; the buffers, the presents and the
 * frame event come with step 2. */
#ifndef SV_DISPLAY_H
#define SV_DISPLAY_H

#include <stdint.h>

/* Opens the display if the host has one: the mode found and printed, two
 * frame buffers made and mapped, the first filled with a gradient and on
 * screen. 1 with a display, 0 when the host has none (no device node); a
 * device that is there and fails terminates sv with a message. */
int64_t display_open(void);

#endif /* SV_DISPLAY_H */

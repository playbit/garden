/* The arm64 layout of the framebuffer ioctls in Linux uapi/linux/fb.h.
 * fbdev encodes neither the direction nor the struct size in these numbers. */
#ifndef BEDROCK_FB_ABI_H
#define BEDROCK_FB_ABI_H

#include <stdint.h>

#define FBIOGET_VSCREENINFO   0x4600
#define FBIOGET_FSCREENINFO   0x4602
#define FBIOPAN_DISPLAY       0x4606
#define FB_TYPE_PACKED_PIXELS 0
#define FB_VISUAL_TRUECOLOR   2

struct fb_bitfield {
    uint32_t offset, length, msb_right;
};

struct fb_var_screeninfo {
    uint32_t           xres, yres, xres_virtual, yres_virtual, xoffset, yoffset;
    uint32_t           bits_per_pixel, grayscale;
    struct fb_bitfield red, green, blue, transp;
    uint32_t           nonstd, unused[19];
};

struct fb_fix_screeninfo {
    char     id[16];
    uint64_t smem_start;
    uint32_t smem_len, type, type_aux, visual;
    uint16_t xpanstep, ypanstep, ywrapstep, pad;
    uint32_t line_length;
    uint64_t mmio_start;
    uint32_t mmio_len, accel;
    uint16_t capabilities, reserved[2];
};

_Static_assert(sizeof(struct fb_var_screeninfo) == 160, "FBIOGET_VSCREENINFO");
_Static_assert(sizeof(struct fb_fix_screeninfo) == 80, "FBIOGET_FSCREENINFO");
#endif

/* sv/drm_abi.h: the DRM/KMS interface sv uses, mirrored from the Linux UAPI
 * headers <drm/drm.h>, <drm/drm_mode.h> and <drm/drm_fourcc.h>, and from
 * the kernel's documentation of them (Documentation/gpu/drm-uapi.rst).
 * Interfaces are not code (AGENTS.md section 1); with this file sv includes
 * no host header. Only what sv uses is here. Every struct is laid out as
 * the kernel defines it, and the static assertions pin the ioctl numbers,
 * which encode the sizes, to the values the UAPI headers expand to on
 * arm64, so that a transcription slip fails the build rather than an
 * ioctl. docs/m4.md 2.
 */
#ifndef SV_DRM_ABI_H
#define SV_DRM_ABI_H

#include <stdint.h>

/* <asm-generic/ioctl.h>, as sv/kvm_abi.h lays it out: nr in bits 0..7, the
 * type in 8..15, the size in 16..29, the direction in 30..31. DRM's type is
 * 'd', 0x64, and every ioctl here is _IOWR: the kernel reads the argument
 * and writes it back, direction 3. */
#define DRM_IOWR(nr, type) \
    (((uint64_t)3 << 30) | ((uint64_t)sizeof(type) << 16) | ((uint64_t)0x64 << 8) | (uint64_t)(nr))

/* A mode, as a connector reports it and SETCRTC takes it. */
#define DRM_DISPLAY_MODE_LEN    32
#define DRM_MODE_TYPE_PREFERRED (1u << 3) /* in type: the connector's native mode */
struct drm_mode_modeinfo {
    uint32_t clock; /* kHz */
    uint16_t hdisplay, hsync_start, hsync_end, htotal, hskew;
    uint16_t vdisplay, vsync_start, vsync_end, vtotal, vscan;
    uint32_t vrefresh; /* Hz */
    uint32_t flags;
    uint32_t type;
    char     name[DRM_DISPLAY_MODE_LEN];
};

/* GETRESOURCES: the ids of the device's objects. Called with the counts 0
 * to learn them, then with arrays of that many ids to fill. */
struct drm_mode_card_res {
    uint64_t fb_id_ptr, crtc_id_ptr, connector_id_ptr, encoder_id_ptr;
    uint32_t count_fbs, count_crtcs, count_connectors, count_encoders;
    uint32_t min_width, max_width, min_height, max_height;
};

/* GETCONNECTOR: one connector, the same two-call shape for its modes and
 * its encoders; the second call copies only when the room offered holds
 * every mode. connection is enum drm_connector_status of
 * <drm/drm_connector.h>, which the UAPI header names: connected is 1. */
#define DRM_MODE_CONNECTED 1
struct drm_mode_get_connector {
    uint64_t encoders_ptr, modes_ptr, props_ptr, prop_values_ptr;
    uint32_t count_modes, count_props, count_encoders;
    uint32_t encoder_id; /* the encoder driving it now, 0 for none */
    uint32_t connector_id;
    uint32_t connector_type, connector_type_id;
    uint32_t connection; /* DRM_MODE_CONNECTED, or not */
    uint32_t mm_width, mm_height;
    uint32_t subpixel;
    uint32_t pad;
};

/* GETENCODER: what a connector's encoder can drive. */
struct drm_mode_get_encoder {
    uint32_t encoder_id, encoder_type;
    uint32_t crtc_id;        /* the CRTC it drives now, 0 for none */
    uint32_t possible_crtcs; /* a bit per CRTC, in GETRESOURCES's order */
    uint32_t possible_clones;
};

/* SETCRTC: the CRTC shows framebuffer fb_id with mode, on the connectors
 * listed. The first frame goes up this way; later ones flip. */
struct drm_mode_crtc {
    uint64_t                 set_connectors_ptr;
    uint32_t                 count_connectors;
    uint32_t                 crtc_id, fb_id;
    uint32_t                 x, y; /* where in the framebuffer the mode starts */
    uint32_t                 gamma_size;
    uint32_t                 mode_valid;
    struct drm_mode_modeinfo mode;
};

/* Dumb buffers: the driver's memory for width x height at bpp bits per
 * pixel, mapped through the device descriptor at the offset MAP_DUMB
 * gives, for a CPU to draw into. */
struct drm_mode_create_dumb {
    uint32_t height, width, bpp, flags;
    uint32_t handle; /* out: the buffer's GEM handle */
    uint32_t pitch;  /* out: bytes per row, as the driver likes it */
    uint64_t size;   /* out: bytes to map */
};
struct drm_mode_map_dumb {
    uint32_t handle, pad;
    uint64_t offset; /* out: for mmap on the device */
};

/* ADDFB2: a framebuffer over a buffer, one plane of the format named by
 * its fourcc; XRGB8888 is "XR24", x:R:G:B 8:8:8:8 little-endian. */
#define DRM_FORMAT_XRGB8888 0x34325258u
struct drm_mode_fb_cmd2 {
    uint32_t fb_id; /* out */
    uint32_t width, height;
    uint32_t pixel_format;
    uint32_t flags;
    uint32_t handles[4], pitches[4], offsets[4];
    uint64_t modifier[4];
};

#define DRM_IOCTL_MODE_GETRESOURCES DRM_IOWR(0xA0, struct drm_mode_card_res)
#define DRM_IOCTL_MODE_SETCRTC      DRM_IOWR(0xA2, struct drm_mode_crtc)
#define DRM_IOCTL_MODE_GETENCODER   DRM_IOWR(0xA6, struct drm_mode_get_encoder)
#define DRM_IOCTL_MODE_GETCONNECTOR DRM_IOWR(0xA7, struct drm_mode_get_connector)
#define DRM_IOCTL_MODE_CREATE_DUMB  DRM_IOWR(0xB2, struct drm_mode_create_dumb)
#define DRM_IOCTL_MODE_MAP_DUMB     DRM_IOWR(0xB3, struct drm_mode_map_dumb)
#define DRM_IOCTL_MODE_ADDFB2       DRM_IOWR(0xB8, struct drm_mode_fb_cmd2)

_Static_assert(sizeof(struct drm_mode_modeinfo) == 68, "drm_mode_modeinfo");
_Static_assert(DRM_IOCTL_MODE_GETRESOURCES == 0xC04064A0, "DRM_IOCTL_MODE_GETRESOURCES");
_Static_assert(DRM_IOCTL_MODE_SETCRTC == 0xC06864A2, "DRM_IOCTL_MODE_SETCRTC");
_Static_assert(DRM_IOCTL_MODE_GETENCODER == 0xC01464A6, "DRM_IOCTL_MODE_GETENCODER");
_Static_assert(DRM_IOCTL_MODE_GETCONNECTOR == 0xC05064A7, "DRM_IOCTL_MODE_GETCONNECTOR");
_Static_assert(DRM_IOCTL_MODE_CREATE_DUMB == 0xC02064B2, "DRM_IOCTL_MODE_CREATE_DUMB");
_Static_assert(DRM_IOCTL_MODE_MAP_DUMB == 0xC01064B3, "DRM_IOCTL_MODE_MAP_DUMB");
_Static_assert(DRM_IOCTL_MODE_ADDFB2 == 0xC06864B8, "DRM_IOCTL_MODE_ADDFB2");

#endif /* SV_DRM_ABI_H */

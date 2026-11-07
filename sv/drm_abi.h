/* sv/drm_abi.h: the DRM/KMS interface sv uses, mirrored from the Linux UAPI
 * headers <drm/drm.h>, <drm/drm_mode.h> and <drm/drm_fourcc.h>, and from
 * the kernel's documentation of them (Documentation/gpu/drm-uapi.rst and
 * drm-kms.rst, "Atomic Mode Setting"). Interfaces are not code (AGENTS.md
 * section 1); with this file sv includes no host header. Only what sv uses
 * is here. Every struct is laid out as the kernel defines it, and the
 * static assertions pin the ioctl numbers, which encode the sizes, to the
 * values the UAPI headers expand to on arm64, so that a transcription slip
 * fails the build rather than an ioctl. docs/m4.md 2.
 */
#ifndef SV_DRM_ABI_H
#define SV_DRM_ABI_H

#include <stdint.h>

/* <asm-generic/ioctl.h>, as sv/kvm_abi.h lays it out: nr in bits 0..7, the
 * type in 8..15, the size in 16..29, the direction in 30..31. DRM's type is
 * 'd', 0x64. Every mode ioctl is _IOWR, the kernel reads the argument and
 * writes it back, direction 3; SET_CLIENT_CAP is _IOW, direction 1. */
#define DRM_IOC(dir, nr, type)                                                        \
    (((uint64_t)(dir) << 30) | ((uint64_t)sizeof(type) << 16) | ((uint64_t)0x64 << 8) \
     | (uint64_t)(nr))
#define DRM_IOW(nr, type)  DRM_IOC(1, nr, type)
#define DRM_IOWR(nr, type) DRM_IOC(3, nr, type)

/* SET_CLIENT_CAP: what this client understands. Universal planes make the
 * primary plane an object; atomic makes MODE_ATOMIC available. */
#define DRM_CLIENT_CAP_UNIVERSAL_PLANES 2
#define DRM_CLIENT_CAP_ATOMIC           3
struct drm_set_client_cap {
    uint64_t capability;
    uint64_t value;
};

/* A mode, as a connector reports it and a MODE_ID blob carries it. */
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

/* GETPLANERESOURCES and GETPLANE: the planes, and which CRTCs each may
 * feed. The plane whose "type" property is primary (enum drm_plane_type
 * of <drm/drm_plane.h>, which the property's enum names: 1) carries the
 * framebuffer. */
#define DRM_PLANE_TYPE_PRIMARY 1
struct drm_mode_get_plane_res {
    uint64_t plane_id_ptr;
    uint32_t count_planes;
};
struct drm_mode_get_plane {
    uint32_t plane_id;
    uint32_t crtc_id, fb_id; /* what it shows now */
    uint32_t possible_crtcs; /* a bit per CRTC, in GETRESOURCES's order */
    uint32_t gamma_size;
    uint32_t count_format_types;
    uint64_t format_type_ptr;
};

/* OBJ_GETPROPERTIES and GETPROPERTY: an object's properties, by id and
 * value, and a property's name, which is how the commits below find the
 * ids they set. */
#define DRM_MODE_OBJECT_CRTC      0xcccccccc
#define DRM_MODE_OBJECT_CONNECTOR 0xc0c0c0c0
#define DRM_MODE_OBJECT_PLANE     0xeeeeeeee
#define DRM_PROP_NAME_LEN         32
struct drm_mode_obj_get_properties {
    uint64_t props_ptr, prop_values_ptr;
    uint32_t count_props;
    uint32_t obj_id, obj_type;
};
struct drm_mode_get_property {
    uint64_t values_ptr, enum_blob_ptr;
    uint32_t prop_id;
    uint32_t flags;
    char     name[DRM_PROP_NAME_LEN];
    uint32_t count_values, count_enum_blobs;
};

/* CREATEPROPBLOB: bytes the kernel keeps under an id, here a mode for the
 * CRTC's MODE_ID. */
struct drm_mode_create_blob {
    uint64_t data;
    uint32_t length;
    uint32_t blob_id; /* out */
};

/* ATOMIC: one commit of property values on objects, all or nothing:
 * count_objs object ids, as many counts of properties, then the property
 * ids and their values in that order. ALLOW_MODESET for the first frame;
 * PAGE_FLIP_EVENT with NONBLOCK for a present, which queues a
 * drm_event_vblank with user_data on the descriptor when it is on screen. */
#define DRM_MODE_PAGE_FLIP_EVENT      0x0001
#define DRM_MODE_ATOMIC_NONBLOCK      0x0200
#define DRM_MODE_ATOMIC_ALLOW_MODESET 0x0400
struct drm_mode_atomic {
    uint32_t flags;
    uint32_t count_objs;
    uint64_t objs_ptr, count_props_ptr, props_ptr, prop_values_ptr;
    uint64_t reserved;
    uint64_t user_data;
};
#define DRM_EVENT_FLIP_COMPLETE 0x02
struct drm_event_vblank {
    uint32_t type, length; /* struct drm_event: DRM_EVENT_FLIP_COMPLETE, 32 */
    uint64_t user_data;
    uint32_t tv_sec, tv_usec; /* CLOCK_MONOTONIC, when the flip completed */
    uint32_t sequence, crtc_id;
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

#define DRM_IOCTL_SET_CLIENT_CAP         DRM_IOW(0x0d, struct drm_set_client_cap)
#define DRM_IOCTL_MODE_GETRESOURCES      DRM_IOWR(0xA0, struct drm_mode_card_res)
#define DRM_IOCTL_MODE_GETENCODER        DRM_IOWR(0xA6, struct drm_mode_get_encoder)
#define DRM_IOCTL_MODE_GETCONNECTOR      DRM_IOWR(0xA7, struct drm_mode_get_connector)
#define DRM_IOCTL_MODE_GETPROPERTY       DRM_IOWR(0xAA, struct drm_mode_get_property)
#define DRM_IOCTL_MODE_CREATE_DUMB       DRM_IOWR(0xB2, struct drm_mode_create_dumb)
#define DRM_IOCTL_MODE_MAP_DUMB          DRM_IOWR(0xB3, struct drm_mode_map_dumb)
#define DRM_IOCTL_MODE_GETPLANERESOURCES DRM_IOWR(0xB5, struct drm_mode_get_plane_res)
#define DRM_IOCTL_MODE_GETPLANE          DRM_IOWR(0xB6, struct drm_mode_get_plane)
#define DRM_IOCTL_MODE_ADDFB2            DRM_IOWR(0xB8, struct drm_mode_fb_cmd2)
#define DRM_IOCTL_MODE_OBJ_GETPROPERTIES DRM_IOWR(0xB9, struct drm_mode_obj_get_properties)
#define DRM_IOCTL_MODE_ATOMIC            DRM_IOWR(0xBC, struct drm_mode_atomic)
#define DRM_IOCTL_MODE_CREATEPROPBLOB    DRM_IOWR(0xBD, struct drm_mode_create_blob)

_Static_assert(sizeof(struct drm_mode_modeinfo) == 68, "drm_mode_modeinfo");
_Static_assert(sizeof(struct drm_event_vblank) == 32, "drm_event_vblank");
_Static_assert(DRM_IOCTL_SET_CLIENT_CAP == 0x4010640D, "DRM_IOCTL_SET_CLIENT_CAP");
_Static_assert(DRM_IOCTL_MODE_GETRESOURCES == 0xC04064A0, "DRM_IOCTL_MODE_GETRESOURCES");
_Static_assert(DRM_IOCTL_MODE_GETENCODER == 0xC01464A6, "DRM_IOCTL_MODE_GETENCODER");
_Static_assert(DRM_IOCTL_MODE_GETCONNECTOR == 0xC05064A7, "DRM_IOCTL_MODE_GETCONNECTOR");
_Static_assert(DRM_IOCTL_MODE_GETPROPERTY == 0xC04064AA, "DRM_IOCTL_MODE_GETPROPERTY");
_Static_assert(DRM_IOCTL_MODE_CREATE_DUMB == 0xC02064B2, "DRM_IOCTL_MODE_CREATE_DUMB");
_Static_assert(DRM_IOCTL_MODE_MAP_DUMB == 0xC01064B3, "DRM_IOCTL_MODE_MAP_DUMB");
_Static_assert(DRM_IOCTL_MODE_GETPLANERESOURCES == 0xC01064B5, "DRM_IOCTL_MODE_GETPLANERESOURCES");
_Static_assert(DRM_IOCTL_MODE_GETPLANE == 0xC02064B6, "DRM_IOCTL_MODE_GETPLANE");
_Static_assert(DRM_IOCTL_MODE_ADDFB2 == 0xC06864B8, "DRM_IOCTL_MODE_ADDFB2");
_Static_assert(DRM_IOCTL_MODE_OBJ_GETPROPERTIES == 0xC02064B9, "DRM_IOCTL_MODE_OBJ_GETPROPERTIES");
_Static_assert(DRM_IOCTL_MODE_ATOMIC == 0xC03864BC, "DRM_IOCTL_MODE_ATOMIC");
_Static_assert(DRM_IOCTL_MODE_CREATEPROPBLOB == 0xC01064BD, "DRM_IOCTL_MODE_CREATEPROPBLOB");

#endif /* SV_DRM_ABI_H */

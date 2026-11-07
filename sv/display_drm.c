/* sv/display_drm.c: sv/display.h on Linux DRM/KMS, legacy modesetting
 * with dumb buffers (docs/m4.md 2). The DRM definitions come from
 * sv/drm_abi.h. References: Documentation/gpu/drm-uapi.rst and the UAPI
 * headers it describes; the two-call shape of GETRESOURCES and
 * GETCONNECTOR, the counts first and then the arrays, is theirs. The
 * first process to open the device is its master, which SETCRTC needs. */
#include "sv/display.h"

#include "cell/sys.h"
#include "sv/drm_abi.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sv.h"

#define BUFFERS   2  /* the one on screen and the one being drawn */
#define IDS_MAX   8  /* CRTCs, connectors or encoders: a VM's device has one of each */
#define MODES_MAX 64 /* modes of one connector: the host's and the standard list */

static int64_t                  fd = -1;
static uint32_t                 crtc_id;
static uint32_t                 connector_id;
static struct drm_mode_modeinfo mode;
static uint32_t                 pitch;       /* bytes per row of a buffer */
static uint64_t                 buffer_size; /* bytes mapped per buffer */
static uint32_t                 fb_id[BUFFERS];
static uint8_t*                 pixels[BUFFERS];

static _Noreturn void fail(const char* what, int64_t err) {
    print_str(SV_STDERR, "sv: display: ");
    print_str(SV_STDERR, what);
    print_str(SV_STDERR, " failed: errno ");
    print_i64(SV_STDERR, -err);
    print_str(SV_STDERR, "\n");
    sv_exit(SV_EXIT_SV_ERROR);
}

static void drm(const char* what, uint64_t request, void* arg) {
    int64_t r = linux_ioctl(fd, request, arg);
    if (r < 0) {
        fail(what, r);
    }
}

/* The connector's modes: the preferred one, or its first. 1 when the
 * connector is connected and has a mode. */
static int connector_mode(uint32_t id) {
    static struct drm_mode_modeinfo modes[MODES_MAX];
    struct drm_mode_get_connector   con;
    memset(&con, 0, sizeof con);
    con.connector_id = id;
    drm("GETCONNECTOR", DRM_IOCTL_MODE_GETCONNECTOR, &con);
    if (con.connection != DRM_MODE_CONNECTED || con.count_modes == 0) {
        return 0;
    }
    /* The second call copies only when the room offered holds every mode,
     * and the count can differ from the first call's: the room is the
     * whole array, and the count that comes back is checked against it. */
    con.count_modes = MODES_MAX;
    con.count_props = 0;
    con.count_encoders = 0;
    con.modes_ptr = (uint64_t)(uintptr_t)modes;
    drm("GETCONNECTOR", DRM_IOCTL_MODE_GETCONNECTOR, &con);
    if (con.count_modes == 0 || con.count_modes > MODES_MAX) {
        sv_die("display: the connector's modes do not fit MODES_MAX");
    }
    mode = modes[0];
    for (uint32_t i = 0; i < con.count_modes; i++) {
        if ((modes[i].type & DRM_MODE_TYPE_PREFERRED) != 0) {
            mode = modes[i];
            break;
        }
    }
    connector_id = id;
    return 1;
}

/* The CRTC for a connector: the one its encoder drives, or the first its
 * encoder could drive. */
static void connector_crtc(const uint32_t* crtcs, uint32_t crtc_count) {
    static uint32_t               encoders[IDS_MAX];
    struct drm_mode_get_connector con;
    memset(&con, 0, sizeof con);
    con.connector_id = connector_id;
    con.count_encoders = IDS_MAX;
    con.encoders_ptr = (uint64_t)(uintptr_t)encoders;
    drm("GETCONNECTOR", DRM_IOCTL_MODE_GETCONNECTOR, &con);
    uint32_t encoder_id = con.encoder_id;
    if (encoder_id == 0) {
        if (con.count_encoders == 0) {
            sv_die("display: the connector has no encoder");
        }
        encoder_id = encoders[0];
    }
    struct drm_mode_get_encoder enc;
    memset(&enc, 0, sizeof enc);
    enc.encoder_id = encoder_id;
    drm("GETENCODER", DRM_IOCTL_MODE_GETENCODER, &enc);
    crtc_id = enc.crtc_id;
    for (uint32_t i = 0; crtc_id == 0 && i < crtc_count; i++) {
        if ((enc.possible_crtcs & (1u << i)) != 0) {
            crtc_id = crtcs[i];
        }
    }
    if (crtc_id == 0) {
        sv_die("display: no CRTC for the connector");
    }
}

/* The device's connector and CRTC: the first connected connector that has
 * a mode. */
static void find_mode(void) {
    static uint32_t          crtcs[IDS_MAX];
    static uint32_t          connectors[IDS_MAX];
    struct drm_mode_card_res res;
    memset(&res, 0, sizeof res);
    drm("GETRESOURCES", DRM_IOCTL_MODE_GETRESOURCES, &res);
    if (res.count_crtcs == 0 || res.count_connectors == 0) {
        sv_die("display: the device has no CRTC or no connector");
    }
    if (res.count_crtcs > IDS_MAX) {
        res.count_crtcs = IDS_MAX;
    }
    if (res.count_connectors > IDS_MAX) {
        res.count_connectors = IDS_MAX;
    }
    res.count_fbs = 0;
    res.count_encoders = 0;
    res.crtc_id_ptr = (uint64_t)(uintptr_t)crtcs;
    res.connector_id_ptr = (uint64_t)(uintptr_t)connectors;
    drm("GETRESOURCES", DRM_IOCTL_MODE_GETRESOURCES, &res);
    uint32_t i = 0;
    while (i < res.count_connectors && !connector_mode(connectors[i])) {
        i++;
    }
    if (i == res.count_connectors) {
        sv_die("display: no connector is connected with a mode");
    }
    connector_crtc(crtcs, res.count_crtcs);
}

/* Buffer i: a dumb buffer of the mode's size, mapped at a 2 MiB-aligned
 * host address (a region reserved first, the buffer mapped over its
 * aligned part), so that it can be a memslot like any other (docs/m4.md
 * 2), and a framebuffer over it. */
static void make_buffer(uint32_t i) {
    struct drm_mode_create_dumb create;
    memset(&create, 0, sizeof create);
    create.width = mode.hdisplay;
    create.height = mode.vdisplay;
    create.bpp = 32;
    drm("CREATE_DUMB", DRM_IOCTL_MODE_CREATE_DUMB, &create);
    if (i == 0) {
        pitch = create.pitch;
        buffer_size = create.size;
    } else if (create.pitch != pitch || create.size != buffer_size) {
        sv_die("display: the two buffers differ in layout");
    }
    struct drm_mode_map_dumb map;
    memset(&map, 0, sizeof map);
    map.handle = create.handle;
    drm("MAP_DUMB", DRM_IOCTL_MODE_MAP_DUMB, &map);
    int64_t region = linux_mmap(
        buffer_size + SYS_BLOCK_SIZE,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS,
        -1);
    if (region < 0) {
        fail("mmap of the region", region);
    }
    uint64_t aligned = ((uint64_t)region + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1);
    int64_t  p = linux_mmap_at(
        aligned,
        buffer_size,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_SHARED | LINUX_MAP_FIXED,
        fd,
        map.offset);
    if (p < 0) {
        fail("mmap of the buffer", p);
    }
    pixels[i] = (uint8_t*)(uintptr_t)p;
    struct drm_mode_fb_cmd2 fb;
    memset(&fb, 0, sizeof fb);
    fb.width = mode.hdisplay;
    fb.height = mode.vdisplay;
    fb.pixel_format = DRM_FORMAT_XRGB8888;
    fb.handles[0] = create.handle;
    fb.pitches[0] = pitch;
    drm("ADDFB2", DRM_IOCTL_MODE_ADDFB2, &fb);
    fb_id[i] = fb.fb_id;
}

/* The first light: a gradient, green along x and blue along y, so that
 * the orientation is visible and a solid color could not be a default. */
static void first_light(uint8_t* buffer) {
    for (uint32_t y = 0; y < mode.vdisplay; y++) {
        uint32_t* row = (uint32_t*)(buffer + (uint64_t)y * pitch);
        for (uint32_t x = 0; x < mode.hdisplay; x++) {
            uint32_t g = 32 + x * 192 / mode.hdisplay;
            uint32_t b = y * 128 / mode.vdisplay;
            row[x] = 0xFF000000u | (g << 8) | b;
        }
    }
}

int64_t display_open(void) {
    fd = linux_openat(LINUX_AT_FDCWD, "/dev/dri/card0", LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (fd == -LINUX_ENOENT) {
        print_str(SV_STDERR, "sv: display: none\n");
        return 0;
    }
    if (fd < 0) {
        fail("open /dev/dri/card0", fd);
    }
    find_mode();
    print_str(SV_STDERR, "sv: display: ");
    print_u64(SV_STDERR, mode.hdisplay);
    print_str(SV_STDERR, "x");
    print_u64(SV_STDERR, mode.vdisplay);
    print_str(SV_STDERR, " at ");
    print_u64(SV_STDERR, mode.vrefresh);
    print_str(SV_STDERR, " Hz, connector ");
    print_u64(SV_STDERR, connector_id);
    print_str(SV_STDERR, ", crtc ");
    print_u64(SV_STDERR, crtc_id);
    print_str(SV_STDERR, "\n");
    for (uint32_t i = 0; i < BUFFERS; i++) {
        make_buffer(i);
    }
    first_light(pixels[0]);
    struct drm_mode_crtc crtc;
    memset(&crtc, 0, sizeof crtc);
    crtc.crtc_id = crtc_id;
    crtc.fb_id = fb_id[0];
    crtc.set_connectors_ptr = (uint64_t)(uintptr_t)&connector_id;
    crtc.count_connectors = 1;
    crtc.mode_valid = 1;
    crtc.mode = mode;
    drm("SETCRTC", DRM_IOCTL_MODE_SETCRTC, &crtc);
    print_str(SV_STDERR, "sv: display: two buffers of pitch ");
    print_u64(SV_STDERR, pitch);
    print_str(SV_STDERR, ", the first frame is on screen\n");
    return 1;
}

/* sv/display_drm.c: the host's device for sv/display.h, Linux DRM/KMS with
 * atomic modesetting and dumb buffers (docs/m4.md 2). The DRM definitions
 * come from sv/drm_abi.h. References: Documentation/gpu/drm-uapi.rst and
 * drm-kms.rst, "Atomic Mode Setting", and the UAPI headers they describe;
 * the two-call shape of GETRESOURCES and GETCONNECTOR, the counts first
 * and then the arrays, is theirs, and so is finding the properties a
 * commit sets by their names. The first process to open the device is its
 * master, which a commit needs. */
#include "sv/display.h"
#include "sv/drm_abi.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sv.h"

#define BUFFERS    2  /* the one on screen and the one being drawn */
#define IDS_MAX    8  /* CRTCs, connectors or encoders: a VM's device has one of each */
#define PLANES_MAX 32 /* planes of the device */
#define MODES_MAX  64 /* modes of one connector: the host's and the standard list */
#define PROPS_MAX  64 /* properties of one object */
#define COMMIT_MAX 16 /* properties one commit sets */

static int64_t                  fd = -1;
static uint32_t                 crtc_id;
static uint32_t                 crtc_index; /* the CRTC's bit in a possible_crtcs */
static uint32_t                 connector_id;
static uint32_t                 plane_id;
static struct drm_mode_modeinfo mode;
static uint32_t                 mode_blob;
static uint32_t                 pitch;       /* bytes per row of a buffer */
static uint64_t                 buffer_size; /* bytes mapped per scanout buffer */
static uint32_t                 fb_id[BUFFERS];
static uint8_t*                 pixels[BUFFERS];

/* The property ids the commits set, found by name once. */
static struct {
    uint32_t active, mode_id;                      /* the CRTC's */
    uint32_t connector_crtc;                       /* the connector's CRTC_ID */
    uint32_t fb, crtc, src_x, src_y, src_w, src_h; /* the plane's */
    uint32_t crtc_x, crtc_y, crtc_w, crtc_h;
} prop;

/* The properties of one object, with their names, while they are looked up. */
static struct {
    uint32_t id;
    uint64_t value;
    char     name[DRM_PROP_NAME_LEN];
} props[PROPS_MAX];
static uint32_t prop_count;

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

static void client_cap(uint64_t capability) {
    struct drm_set_client_cap cap = { .capability = capability, .value = 1 };
    drm("SET_CLIENT_CAP", DRM_IOCTL_SET_CLIENT_CAP, &cap);
}

/* ---- The objects: connector, mode, CRTC, plane ------------------------- */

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

/* The CRTC for the connector: the one its encoder drives, or the first
 * its encoder could drive; and its index, for the planes' bit masks. */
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
        if (con.count_encoders == 0 || con.count_encoders > IDS_MAX) {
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
    crtc_index = crtc_count;
    for (uint32_t i = 0; i < crtc_count; i++) {
        if (crtcs[i] == crtc_id) {
            crtc_index = i;
        }
    }
    if (crtc_id == 0 || crtc_index == crtc_count) {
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

/* ---- Properties -------------------------------------------------------- */

/* The properties of object id of type, with their names, into props[]. */
static void load_props(uint32_t id, uint32_t type) {
    static uint32_t                    ids[PROPS_MAX];
    static uint64_t                    values[PROPS_MAX];
    struct drm_mode_obj_get_properties get;
    memset(&get, 0, sizeof get);
    get.obj_id = id;
    get.obj_type = type;
    get.count_props = PROPS_MAX;
    get.props_ptr = (uint64_t)(uintptr_t)ids;
    get.prop_values_ptr = (uint64_t)(uintptr_t)values;
    drm("OBJ_GETPROPERTIES", DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &get);
    if (get.count_props > PROPS_MAX) {
        sv_die("display: an object has more properties than PROPS_MAX");
    }
    prop_count = get.count_props;
    for (uint32_t i = 0; i < prop_count; i++) {
        struct drm_mode_get_property p;
        memset(&p, 0, sizeof p);
        p.prop_id = ids[i];
        drm("GETPROPERTY", DRM_IOCTL_MODE_GETPROPERTY, &p);
        props[i].id = ids[i];
        props[i].value = values[i];
        memcpy(props[i].name, p.name, DRM_PROP_NAME_LEN);
    }
}

/* The id of the property called name among those loaded, and its value
 * when wanted. The kernel documents every name the commits use, so a
 * device without one cannot be driven and sv says which. */
static uint32_t find_prop(const char* name, uint64_t* value) {
    uint64_t n = 0;
    while (name[n] != 0) {
        n++;
    }
    for (uint32_t i = 0; i < prop_count; i++) {
        if (n < DRM_PROP_NAME_LEN && memcmp(props[i].name, name, n + 1) == 0) {
            if (value != NULL) {
                *value = props[i].value;
            }
            return props[i].id;
        }
    }
    print_str(SV_STDERR, "sv: display: the device has no property ");
    print_str(SV_STDERR, name);
    print_str(SV_STDERR, "\n");
    sv_exit(SV_EXIT_SV_ERROR);
}

/* The CRTC's primary plane: a plane that may feed the CRTC and whose type
 * is primary; its properties. Then the CRTC's and the connector's. */
static void find_plane_and_props(void) {
    static uint32_t               planes[PLANES_MAX];
    struct drm_mode_get_plane_res res;
    memset(&res, 0, sizeof res);
    res.count_planes = PLANES_MAX;
    res.plane_id_ptr = (uint64_t)(uintptr_t)planes;
    drm("GETPLANERESOURCES", DRM_IOCTL_MODE_GETPLANERESOURCES, &res);
    if (res.count_planes == 0 || res.count_planes > PLANES_MAX) {
        sv_die("display: the planes do not fit PLANES_MAX");
    }
    for (uint32_t i = 0; i < res.count_planes && plane_id == 0; i++) {
        struct drm_mode_get_plane p;
        memset(&p, 0, sizeof p);
        p.plane_id = planes[i];
        drm("GETPLANE", DRM_IOCTL_MODE_GETPLANE, &p);
        if ((p.possible_crtcs & (1u << crtc_index)) == 0) {
            continue;
        }
        uint64_t type;
        load_props(planes[i], DRM_MODE_OBJECT_PLANE);
        (void)find_prop("type", &type);
        if (type == DRM_PLANE_TYPE_PRIMARY) {
            plane_id = planes[i];
        }
    }
    if (plane_id == 0) {
        sv_die("display: no primary plane for the CRTC");
    }
    prop.fb = find_prop("FB_ID", NULL);
    prop.crtc = find_prop("CRTC_ID", NULL);
    prop.src_x = find_prop("SRC_X", NULL);
    prop.src_y = find_prop("SRC_Y", NULL);
    prop.src_w = find_prop("SRC_W", NULL);
    prop.src_h = find_prop("SRC_H", NULL);
    prop.crtc_x = find_prop("CRTC_X", NULL);
    prop.crtc_y = find_prop("CRTC_Y", NULL);
    prop.crtc_w = find_prop("CRTC_W", NULL);
    prop.crtc_h = find_prop("CRTC_H", NULL);
    load_props(crtc_id, DRM_MODE_OBJECT_CRTC);
    prop.active = find_prop("ACTIVE", NULL);
    prop.mode_id = find_prop("MODE_ID", NULL);
    load_props(connector_id, DRM_MODE_OBJECT_CONNECTOR);
    prop.connector_crtc = find_prop("CRTC_ID", NULL);
}

/* ---- Buffers ------------------------------------------------------------ */

/* Scanout buffer i: a dumb buffer of the mode's size, mapped for the copy,
 * and a framebuffer over it. */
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
    int64_t p = linux_mmap_at(
        0, buffer_size, LINUX_PROT_READ | LINUX_PROT_WRITE, LINUX_MAP_SHARED, fd, map.offset);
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

/* ---- Commits ------------------------------------------------------------ */

/* One atomic commit in the making: objects, each followed by its
 * properties, as MODE_ATOMIC wants them. */
struct commit {
    uint32_t objs[3];
    uint32_t counts[3];
    uint32_t count_objs;
    uint32_t props[COMMIT_MAX];
    uint64_t values[COMMIT_MAX];
    uint32_t count_props;
};

static void commit_set(struct commit* c, uint32_t obj, uint32_t id, uint64_t value) {
    if (c->count_objs == 0 || c->objs[c->count_objs - 1] != obj) {
        if (c->count_objs == 3) {
            sv_die("display: a commit with more objects than it holds");
        }
        c->objs[c->count_objs] = obj;
        c->counts[c->count_objs] = 0;
        c->count_objs++;
    }
    if (c->count_props == COMMIT_MAX) {
        sv_die("display: a commit with more properties than COMMIT_MAX");
    }
    c->counts[c->count_objs - 1]++;
    c->props[c->count_props] = id;
    c->values[c->count_props] = value;
    c->count_props++;
}

static void commit_do(struct commit* c, uint32_t flags, uint64_t user_data) {
    struct drm_mode_atomic a;
    memset(&a, 0, sizeof a);
    a.flags = flags;
    a.count_objs = c->count_objs;
    a.objs_ptr = (uint64_t)(uintptr_t)c->objs;
    a.count_props_ptr = (uint64_t)(uintptr_t)c->counts;
    a.props_ptr = (uint64_t)(uintptr_t)c->props;
    a.prop_values_ptr = (uint64_t)(uintptr_t)c->values;
    a.user_data = user_data;
    drm("ATOMIC", DRM_IOCTL_MODE_ATOMIC, &a);
}

/* The first frame: the CRTC active with the mode, the connector on the
 * CRTC, the plane showing buffer 0 over the whole mode. The source
 * rectangle is in 16.16 fixed point, as the plane's properties are. */
static void modeset(void) {
    struct drm_mode_create_blob blob;
    memset(&blob, 0, sizeof blob);
    blob.data = (uint64_t)(uintptr_t)&mode;
    blob.length = sizeof mode;
    drm("CREATEPROPBLOB", DRM_IOCTL_MODE_CREATEPROPBLOB, &blob);
    mode_blob = blob.blob_id;
    struct commit c;
    memset(&c, 0, sizeof c);
    commit_set(&c, crtc_id, prop.active, 1);
    commit_set(&c, crtc_id, prop.mode_id, mode_blob);
    commit_set(&c, connector_id, prop.connector_crtc, crtc_id);
    commit_set(&c, plane_id, prop.fb, fb_id[0]);
    commit_set(&c, plane_id, prop.crtc, crtc_id);
    commit_set(&c, plane_id, prop.src_x, 0);
    commit_set(&c, plane_id, prop.src_y, 0);
    commit_set(&c, plane_id, prop.src_w, (uint64_t)mode.hdisplay << 16);
    commit_set(&c, plane_id, prop.src_h, (uint64_t)mode.vdisplay << 16);
    commit_set(&c, plane_id, prop.crtc_x, 0);
    commit_set(&c, plane_id, prop.crtc_y, 0);
    commit_set(&c, plane_id, prop.crtc_w, mode.hdisplay);
    commit_set(&c, plane_id, prop.crtc_h, mode.vdisplay);
    commit_do(&c, DRM_MODE_ATOMIC_ALLOW_MODESET, 0);
}

/* ---- The layer's device side (sv/display.h) ----------------------------- */

int64_t drm_display_open(struct display_mode* m) {
    fd = linux_openat(LINUX_AT_FDCWD, "/dev/dri/card0", LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (fd == -LINUX_ENOENT) {
        return 0;
    }
    if (fd < 0) {
        fail("open /dev/dri/card0", fd);
    }
    client_cap(DRM_CLIENT_CAP_UNIVERSAL_PLANES);
    client_cap(DRM_CLIENT_CAP_ATOMIC);
    find_mode();
    find_plane_and_props();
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
    print_str(SV_STDERR, ", plane ");
    print_u64(SV_STDERR, plane_id);
    print_str(SV_STDERR, "\n");
    for (uint32_t i = 0; i < BUFFERS; i++) {
        make_buffer(i);
    }
    first_light(pixels[0]);
    modeset();
    print_str(SV_STDERR, "sv: display: two buffers of pitch ");
    print_u64(SV_STDERR, pitch);
    print_str(SV_STDERR, ", the first frame is on screen\n");
    m->w = mode.hdisplay;
    m->h = mode.vdisplay;
    m->pitch = pitch;
    m->period_ns = mode.vrefresh == 0 ? 16666667 : 1000000000u / mode.vrefresh;
    return 1;
}

/* A present: the frame copied into scanout buffer i, which the plane shows
 * from the next vblank, and the event with frame as its tag follows on the
 * descriptor. */
void drm_display_present(uint32_t i, uint64_t frame, const uint8_t* src) {
    memcpy(pixels[i], src, (uint64_t)pitch * mode.vdisplay);
    struct commit c;
    memset(&c, 0, sizeof c);
    commit_set(&c, plane_id, prop.fb, fb_id[i]);
    commit_do(&c, DRM_MODE_PAGE_FLIP_EVENT | DRM_MODE_ATOMIC_NONBLOCK, frame);
}

int64_t drm_display_fd(void) {
    return fd;
}

uint64_t drm_display_shown(uint64_t* when_ns) {
    struct drm_event_vblank ev;
    int64_t                 r = linux_read(fd, &ev, sizeof ev);
    if (r < 0) {
        fail("reading the flip event", r);
    }
    if (r != sizeof ev || ev.type != DRM_EVENT_FLIP_COMPLETE || ev.length != sizeof ev) {
        sv_die("display: an event that is not a flip's");
    }
    *when_ns = (uint64_t)ev.tv_sec * 1000000000u + (uint64_t)ev.tv_usec * 1000u;
    return ev.user_data;
}

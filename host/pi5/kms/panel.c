/* Pi 5 DSI presenter. Bedrock supplies an RP1 primary node on fd 5.
 * libdrm, Linux UAPI drm_mode.h: allocate on the display device, export
 * through PRIME, then alternate only after DRM_EVENT_FLIP_COMPLETE.
 * Neither this process nor the renderer maps the scanout on the CPU. */
#include <drm_fourcc.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

enum { CARD = 5, WIDTH = 720, HEIGHT = 1280 };
static uint32_t        crtc, connector, fb[2], pitch;
static int             dma[2];
static drmModeModeInfo mode;

static _Noreturn void fail(const char* what) {
    perror(what);
    exit(1);
}

static void setup(void) {
    drmModeRes* r = drmModeGetResources(CARD);
    if (!r || r->count_crtcs != 1 || r->count_connectors != 1)
        fail("panel: expected one DSI CRTC and connector");
    crtc = r->crtcs[0];
    connector = r->connectors[0];
    drmModeFreeResources(r);
    drmModeConnector* c = drmModeGetConnector(CARD, connector);
    if (!c || c->connector_type != DRM_MODE_CONNECTOR_DSI || c->connection != DRM_MODE_CONNECTED)
        fail("panel: disconnected DSI");
    for (int i = 0; i < c->count_modes; ++i) {
        if (c->modes[i].hdisplay == WIDTH && c->modes[i].vdisplay == HEIGHT) {
            mode = c->modes[i];
            break;
        }
    }
    drmModeFreeConnector(c);
    if (!mode.clock)
        fail("panel: no 720x1280 mode");
    for (int i = 0; i < 2; ++i) {
        uint32_t handles[4] = { 0 }, strides[4] = { 0 }, offsets[4] = { 0 };
        uint64_t size;
        if (drmModeCreateDumbBuffer(CARD, WIDTH, HEIGHT, 32, 0, handles, strides, &size)
            || strides[0] < WIDTH * 4 || strides[0] > 4096 || size < strides[0] * HEIGHT
            || (i && strides[0] != pitch))
            fail("panel: bad linear buffer");
        pitch = strides[0];
        if (drmModeAddFB2(
                CARD, WIDTH, HEIGHT, DRM_FORMAT_ABGR8888, handles, strides, offsets, &fb[i], 0)
            || drmPrimeHandleToFD(CARD, handles[0], DRM_CLOEXEC | DRM_RDWR, &dma[i]))
            fail("panel: PRIME framebuffer");
    }
}

// Keep all sources above the fixed descriptor numbers during the remap.
static int pass(int fd) {
    int high = fcntl(fd, F_DUPFD_CLOEXEC, 8);
    if (high < 0 || close(fd))
        fail("panel: move descriptor");
    return high;
}

static int launch(void) {
    int sock[2];
    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sock))
        fail("panel: socketpair");
    dma[0] = pass(dma[0]);
    dma[1] = pass(dma[1]);
    sock[1] = pass(sock[1]);
    pid_t pid = fork();
    if (pid < 0)
        fail("panel: fork");
    if (!pid) {
        // Overwrite CARD. Only the renderer inherits the ring and its socket.
        if (dup2(dma[0], 5) < 0 || dup2(dma[1], 6) < 0 || dup2(sock[1], 7) < 0)
            fail("panel: renderer descriptors");
        execl("/gpu/service", "/gpu/service", "kms", NULL);
        fail("panel: renderer");
    }
    if (close(3) || close(4) || close(sock[1]) || close(dma[0]) || close(dma[1]))
        fail("panel: close renderer descriptors");
    return sock[0];
}

static void flipped(int fd, unsigned frame, unsigned sec, unsigned usec, void* data) {
    (void)fd;
    (void)frame;
    (void)sec;
    (void)usec;
    *(int*)data = 1;
}

static void flip(uint32_t id) {
    drmEventContext events = { .version = 2, .page_flip_handler = flipped };
    struct pollfd   p = { .fd = CARD, .events = POLLIN };
    int             done = 0;
    if (drmModePageFlip(CARD, crtc, id, DRM_MODE_PAGE_FLIP_EVENT, &done) || poll(&p, 1, 1000) != 1
        || !(p.revents & POLLIN) || drmHandleEvent(CARD, &events) || !done)
        fail("panel: page flip");
}

int main(void) {
    setup();
    int fd = launch();
    if (write(fd, &pitch, sizeof pitch) != sizeof pitch)
        fail("panel: send stride");
    unsigned frames = 0;
    for (;;) {
        uint8_t index;
        ssize_t n = recv(fd, &index, 1, MSG_TRUNC);
        if (n == 0)
            return 0;
        if (n != 1 || index != (frames & 1))
            fail("panel: unexpected buffer");
        if (!frames) {
            if (drmModeSetCrtc(CARD, crtc, fb[0], 0, 0, &connector, 1, &mode))
                fail("panel: set CRTC");
        } else {
            flip(fb[index]);
        }
        if (write(fd, &index, 1) != 1)
            fail("panel: flip acknowledgement");
        ++frames;
        /* The paired bridge can accept a normal boot without a client
         * after a real page flip. /metrics is private to this initramfs. */
        if (frames == 2 && access("/metrics", F_OK) == 0) {
            int ready = open("/metrics/presented", O_WRONLY | O_CREAT | O_EXCL, 0600);
            if (ready < 0 || close(ready))
                fail("panel: signal first flip");
        }
        if (frames <= 3 || frames % 30 == 0)
            fprintf(stderr, "panel: KMS frame %u, stride %u\n", frames, pitch);
    }
}

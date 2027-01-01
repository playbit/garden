/* Pi 5 DSI presenter. Bedrock supplies an RP1 primary node on fd 5.
 * libdrm, Linux UAPI drm_mode.h: allocate on the display device, export
 * through PRIME, then alternate only after DRM_EVENT_FLIP_COMPLETE.
 * Only the separate local review screen uses a CPU mapping. */
#define _GNU_SOURCE
#include "../review.h"
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/un.h>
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
        execl("/gpu/service", "/gpu/service", NULL);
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

// Private buffers for the operator. The renderer never gets their
// handles. Wait for a real scanout before accepting a confirmation key.
static uint32_t      review_fb[2], *mapping[2];
static unsigned      next_review;
static unsigned char glyphs[32][96 * 16];

static int review_open(void) {
    if (access("/review", F_OK) < 0)
        return -1;
    int                fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    struct sockaddr_un address = { .sun_family = AF_UNIX, .sun_path = REVIEW_PATH };
    if (fd < 0 || bind(fd, (struct sockaddr*)&address, sizeof address) || chmod(REVIEW_PATH, 0666)
        || listen(fd, 1))
        fail("panel: review socket");
    return fd;
}

static void draw_review(const struct review_page* page) {
    unsigned index = next_review;
    next_review ^= 1;
    if (!mapping[index]) {
        uint32_t handles[4] = { 0 }, strides[4] = { 0 }, offsets[4] = { 0 };
        uint64_t size, offset;
        int      file = open("/review/type", O_RDONLY | O_CLOEXEC);
        if (file < 0 || read(file, glyphs, sizeof glyphs) != sizeof glyphs || close(file)
            || drmModeCreateDumbBuffer(CARD, WIDTH, HEIGHT, 32, 0, handles, strides, &size)
            || strides[0] != pitch || size < pitch * HEIGHT
            || drmModeAddFB2(
                CARD,
                WIDTH,
                HEIGHT,
                DRM_FORMAT_ABGR8888,
                handles,
                strides,
                offsets,
                &review_fb[index],
                0)
            || drmModeMapDumbBuffer(CARD, handles[0], &offset))
            fail("panel: review buffer");
        mapping[index] = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, CARD, offset);
        if (mapping[index] == MAP_FAILED)
            fail("panel: review mapping");
    }
    uint32_t* pixels = mapping[index];
    for (int y = 0; y < HEIGHT; y++)
        for (int x = 0; x < WIDTH; x++)
            pixels[y * (pitch / 4) + x] = 0xff221c16;
    for (int y = REVIEW_TOP; y < REVIEW_BOTTOM; y++) {
        for (int dx = 0; dx < REVIEW_WIDTH; dx++) {
            pixels[(REVIEW_CLOSE + dx) * (pitch / 4) + WIDTH - 1 - y] = 0xff4e4236;
            if (page->active == REVIEW_PREPARE || page->active == REVIEW_SELECT)
                pixels[(page->active + dx) * (pitch / 4) + WIDTH - 1 - y] = 0xff504b22;
        }
    }
    for (int row = 0; row < 15; row++) {
        for (int col = 0; col < 72; col++) {
            unsigned c = page->lines[row][col];
            if (c < 33 || c > 126)
                continue;
            for (int j = 0; j < 32; ++j) {
                for (int i = 0; i < 16; ++i) {
                    int      x = 64 + col * 16 + i,
                             y = (row == 14 ? (REVIEW_TOP + REVIEW_BOTTOM - 32) / 2 : 48 + row * 42) + j;
                    unsigned a = glyphs[j][(c - 32) * 16 + i];
                    unsigned color = row == 0 || row == 13 ? 0xffb4ffc0 : 0xfffafafa;
                    if (!a)
                        continue;
                    unsigned background = pixels[x * (pitch / 4) + WIDTH - 1 - y];
                    unsigned pixel = 0xff000000;
                    for (int shift = 0; shift < 24; shift += 8) {
                        unsigned fg = (color >> shift) & 255, bg = (background >> shift) & 255;
                        pixel |= ((fg * a + bg * (255 - a)) / 255) << shift;
                    }
                    pixels[x * (pitch / 4) + WIDTH - 1 - y] = pixel;
                }
            }
        }
    }
    flip(review_fb[index]);
}

static int review_update(int listener, uint32_t desktop, int shown) {
    int                client = accept(listener, NULL, NULL);
    struct ucred       peer;
    socklen_t          size = sizeof peer;
    struct review_page page;
    if (client < 0 || getsockopt(client, SOL_SOCKET, SO_PEERCRED, &peer, &size))
        fail("panel: operator credentials");
    if (peer.uid == 65533) {
        if (recv(client, &page, sizeof page, MSG_TRUNC) != sizeof page)
            fail("panel: review request");
        if (page.lines[0][0]) {
            draw_review(&page);
            shown = 1;
        } else if (shown) {
            flip(desktop);
            shown = 0;
        }
        if (write(client, "K", 1) != 1)
            fail("panel: review acknowledgement");
    }
    if (close(client))
        fail("panel: close operator");
    return shown;
}

int main(void) {
    setup();
    int fd = launch();
    if (write(fd, &pitch, sizeof pitch) != sizeof pitch)
        fail("panel: send stride");
    int      review = review_open(), shown = 0;
    unsigned frames = 0;
    for (;;) {
        if (review >= 0 && frames >= 1) {
            struct pollfd fds[] = { { fd, POLLIN, 0 }, { review, POLLIN, 0 } };
            if (poll(fds, 2, -1) < 0)
                fail("panel: poll");
            if (fds[1].revents) {
                shown = review_update(review, fb[(frames - 1) & 1], shown);
                continue;
            }
        }
        uint8_t index;
        ssize_t n = recv(fd, &index, 1, MSG_TRUNC);
        if (n == 0)
            return 0;
        if (n != 1 || index != (frames & 1))
            fail("panel: unexpected buffer");
        if (!frames) {
            /* Close the logo gesture before exposing Home. The later
             * page flip remains the selector's only confirmation. */
            if (review >= 0) {
                int started = open("/review/started", O_WRONLY | O_CREAT | O_EXCL, 0600);
                if (started < 0 || close(started))
                    fail("panel: signal first modeset");
            }
            if (drmModeSetCrtc(CARD, crtc, fb[0], 0, 0, &connector, 1, &mode))
                fail("panel: set CRTC");
        } else if (!shown) {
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

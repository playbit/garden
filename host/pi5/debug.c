/* Pi desktop debug image only. fd 3 is the gateway's agent stream.
 * Set the direct link's local address before giving up root, then let
 * the unprivileged bridge handle TLS. No route off this cable. */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <linux/watchdog.h>
#include <net/if.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

static _Noreturn void fail(const char* what) {
    perror(what);
    exit(1);
}

static void link_up(void) {
    FILE* config = fopen("/debug.key", "r");
    char  ip[INET_ADDRSTRLEN];
    if (!config || fscanf(config, "%15s", ip) != 1 || fclose(config))
        fail("debug: local address");
    int                 fd = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    struct ifreq        req = { .ifr_name = "eth0" };
    struct sockaddr_in* addr = (struct sockaddr_in*)&req.ifr_addr;
    addr->sin_family = AF_INET;
    if (fd < 0 || inet_pton(AF_INET, ip, &addr->sin_addr) != 1)
        fail("debug: IPv4");
    for (int i = 0; ioctl(fd, SIOCSIFADDR, &req) < 0; ++i) {
        if (errno != ENODEV || i >= 100 || usleep(100000))
            fail("debug: eth0");
    }
    addr->sin_addr.s_addr = htonl(0xffff0000);
    if (ioctl(fd, SIOCSIFNETMASK, &req) < 0 || ioctl(fd, SIOCGIFFLAGS, &req) < 0)
        fail("debug: link mask");
    req.ifr_flags |= IFF_UP;
    if (ioctl(fd, SIOCSIFFLAGS, &req) < 0 || close(fd))
        fail("debug: link up");
}

/* Check the boot mark before the renderer takes over. This reads
 * only the logo in fbdev, never a desktop or an imported GPU buffer. */
static int logo_matches(void) {
    int fb = open("/dev/fb0", O_RDONLY);
    int logo = open("/logo.xrgb", O_RDONLY);
    int ok = fb >= 0 && logo >= 0;
    enum { W = 720, H = 1280, SIDE = 160 };
    for (int y = 0; ok && y < SIDE; ++y) {
        unsigned char expected[SIDE * 4], actual[SIDE * 4];
        off_t         pos = (((H - SIDE) / 2 + y) * W + (W - SIDE) / 2) * 4;
        ok = read(logo, expected, sizeof expected) == sizeof expected
          && pread(fb, actual, sizeof actual, pos) == sizeof actual
          && !memcmp(expected, actual, sizeof actual);
    }
    if ((fb >= 0 && close(fb)) || (logo >= 0 && close(logo)))
        fail("debug: closing logo files");
    return ok;
}

int main(void) {
    int logo = logo_matches();
    link_up();
    int watchdog = open("/dev/watchdog0", O_WRONLY);
    int seconds = 15;
    if (watchdog < 0 && errno != ENOENT)
        fail("debug: watchdog");
    if (watchdog >= 0
        && (watchdog != 4 || ioctl(watchdog, WDIOC_SETTIMEOUT, &seconds) < 0 || seconds < 10))
        fail("debug: watchdog timeout");
    if (setgroups(0, NULL) || setgid(65533) || setuid(65533))
        fail("debug: drop privilege");
    execl(
        "/gpu/node",
        "/gpu/node",
        "/debug.mjs",
        "serve",
        watchdog < 0 ? "none" : "watchdog",
        logo ? "matched" : "unknown",
        NULL);
    fail("debug: node");
}

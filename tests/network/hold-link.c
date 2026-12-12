/* Only the offline test image wraps the first request to bring eth0 up.
 * A byte from the harness releases the DHCP worker in this running VM. */
#include "bedrock/linux.h"
#include "bedrock/port.h"
#include "bedrock/bedrock.h"

void __real_dhcp_request(void);

static void await_link(void* unused) {
    (void)unused;
    char    path[PORT_NODE_SIZE];
    int64_t fd = port_node_open(2, LINUX_O_RDONLY, path);
    if (fd < 0)
        bedrock_die("network fixture has no control port");
    /* virtio-console returns EOF until its host attachment connects. */
    for (int i = 0; i < 6000; i++) {
        uint8_t up;
        int64_t n = linux_read(fd, &up, 1);
        if (n == 1 && up == 1) {
            if (linux_close(fd) < 0)
                bedrock_die("network fixture close");
            __real_dhcp_request();
            return;
        }
        const struct linux_timespec delay = { .nsec = 20000000 };
        if ((n != 0 && n != -LINUX_EAGAIN) || linux_ppoll(NULL, 0, &delay) < 0)
            bedrock_die("network fixture control read");
    }
    bedrock_die("network fixture timed out");
}

void __wrap_dhcp_request(void) {
    static uint8_t stack[16384] __attribute__((aligned(16)));
    static int     requested;
    if (!requested && linux_clone_thread(0, stack + sizeof stack, 0, await_link, NULL) < 0)
        bedrock_die("could not start network fixture");
    requested = 1;
}

/* Installed desktop without an Ethernet listener. The only command
 * source is the board's physical keyboard through Bedrock's pipe. */
#include "review.h"
#include <grp.h>
#include <poll.h>
#include <unistd.h>

int main(void) {
    if (setgroups(0, NULL) || setgid(65533) || setuid(65533))
        return 1;
    struct pollfd key = { .fd = 0, .events = POLLIN };
    while (poll(&key, 1, -1) == 1 && key.revents == POLLIN)
        review_key();
    return 1;
}

/* Only Bedrock writes fd 0, from physical keys or the built-in panel.
 * The agent port on fd 3 is serialized with the optional debug
 * listener. No TLS request reaches review_key. */
#include "review.h"
#include "cell/init.h"
#include "cell/source.h"
#include "lib/sha256.h"
#include <linux/input-event-codes.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

struct review {
    unsigned char        installation[16], proposal[32], source[32];
    struct sys_boot_slot current, trial;
};
static struct review pending;
static enum { CLOSED, NOTICE, PREPARE, CHOOSE } action;
static uint64_t           visible;
static int                preparing, hidden;
static struct review_page latest;

int review_visible(void) {
    return action != CLOSED && !hidden;
}

static _Noreturn void fail(const char* what) {
    perror(what);
    exit(1);
}

static uint64_t now(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts))
        fail("review: clock");
    return (uint64_t)ts.tv_sec * 1000000000 + ts.tv_nsec;
}

static void show(const struct review_page* page) {
    int                fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    struct sockaddr_un a = { .sun_family = AF_UNIX, .sun_path = REVIEW_PATH };
    char               ack;
    if (fd < 0 || connect(fd, (struct sockaddr*)&a, sizeof a)
        || write(fd, page, sizeof *page) != sizeof *page || read(fd, &ack, 1) != 1 || ack != 'K'
        || close(fd))
        fail("review: display");
    visible = now();
    fprintf(stderr, "operator: %s %s\n", page->lines[0], page->lines[13]);
}

static void hex(char* text, const unsigned char* bytes) {
    for (int i = 0; i < 32; i++)
        snprintf(text + 2 * i, 3, "%02x", bytes[i]);
}

static void screen(const char* title, const char* instruction) {
    struct review_page p = { 0 };
    snprintf(p.lines[0], 72, "GARDEN    /    %s", title);
    if (pending.current.state == SYS_BOOT_SLOT_ROOT) {
        strcpy(p.lines[2], "Running build");
        hex(p.lines[3], pending.current.binding);
    }
    if (memcmp(pending.source, (unsigned char[32]){ 0 }, 32)) {
        strcpy(p.lines[5], "Home requested sys.garden.main at commit");
        hex(p.lines[6], pending.proposal);
        strcpy(p.lines[7], "Source");
        hex(p.lines[8], pending.source);
    }
    if (pending.trial.state == SYS_BOOT_SLOT_ROOT) {
        strcpy(p.lines[10], action == PREPARE ? "Preparing replaces this trial" : "Prepared build");
        hex(p.lines[11], pending.trial.binding);
    }
    snprintf(p.lines[13], 72, "%s", instruction);
    p.active = action == PREPARE ? REVIEW_PREPARE : action == CHOOSE ? REVIEW_SELECT : 0;
    strcpy(p.lines[12], "Restart: hold both top corners 1s and lift, or hold F12 and tap F9.");
    strcpy(p.lines[14], "      Close  F12");
    if (p.active == REVIEW_PREPARE)
        strcpy(&p.lines[14][29], "Prepare  F11");
    if (p.active == REVIEW_SELECT)
        strcpy(&p.lines[14][54], "Select  F10");
    latest = p;
    if (!hidden)
        show(&latest);
}

/* F12 always toggles, including while the build owns the gateway.
 * Tell Bedrock exactly when the desktop is back on the panel. */
static void toggle(void) {
    if (hidden) {
        hidden = 0;
        show(&latest);
        return;
    }
    show(&(struct review_page){ 0 });
    if (write(0, &visible, sizeof visible) != sizeof visible)
        fail("review: release input");
    if (preparing)
        hidden = 1;
    else
        action = CLOSED;
}

static uint64_t physical_key(uint64_t* stamp) {
    uint64_t packet[2];
    if (read(0, packet, sizeof packet) != sizeof packet)
        fail("review: physical key");
    *stamp = packet[0];
    return packet[1];
}

static void wait_build(void) {
    struct pollfd fds[] = { { 3, POLLIN, 0 }, { 0, POLLIN, 0 } };
    for (;;) {
        if (poll(fds, 2, -1) < 0)
            fail("review: wait");
        if (fds[1].revents) {
            uint64_t stamp;
            if (physical_key(&stamp) == KEY_F12)
                toggle();
        }
        if (fds[0].revents)
            return;
    }
}

static void transfer(void* bytes, size_t size, int sending) {
    unsigned char* b = bytes;
    while (size) {
        if (preparing && !sending)
            wait_build();
        ssize_t n = sending ? write(3, b, size) : read(3, b, size);
        if (n <= 0)
            fail("review: gateway");
        b += n;
        size -= n;
    }
}

// Drain the complete response even on refusal. Collect only the records
// belonging to this request, never a slot supplied by Home.
static int64_t ask(uint32_t type, void* request, uint32_t size, struct review* info, char* hash) {
    struct agent_header h = { type, size };
    transfer(&h, sizeof h, 1);
    transfer(request, size, 1);
    unsigned             rows = 0, used = 0;
    static unsigned char data[AGENT_RECORD_MAX];
    for (;;) {
        transfer(&h, sizeof h, 0);
        if (h.size > sizeof data)
            fail("review: record size");
        transfer(data, h.size, 0);
        if (h.type == AGENT_ERROR)
            return -1;
        if (h.type == AGENT_DONE) {
            struct agent_done done;
            if (h.size != sizeof done)
                return -1;
            memcpy(&done, data, sizeof done);
            if (done.type != type || (info && rows != 7) || (hash && used < 130))
                return -1;
            return done.result;
        }
        if (info && h.type == AGENT_ROOT && h.size == sizeof(struct agent_root)) {
            struct agent_root root;
            memcpy(&root, data, sizeof root);
            if (root.slot == SYS_BOOT_SLOT_CURRENT && root.booted) {
                info->current = root.header;
                rows |= 1;
            } else if (root.slot == SYS_BOOT_SLOT_TRIAL) {
                info->trial = root.header;
                rows |= 2;
            }
        } else if (info && h.type == AGENT_INSTALLATION && h.size == 48) {
            memcpy(info->installation, data, 16);
            memcpy(info->proposal, data + 16, 32);
            rows |= 4;
        } else if (hash && h.type == AGENT_SOURCE_OUT) {
            if (h.size > 255 - used)
                fail("review: hash response");
            memcpy(hash + used, data, h.size);
            used += h.size;
        }
    }
}

static int resolve(void) {
    struct source_request q = { .kind = SOURCE_HASH, .name = "sys.garden.main" };
    hex(q.where, pending.proposal);
    char line[256] = { 0 };
    if (ask(AGENT_SOURCE, &q, sizeof q, NULL, line) || line[64] != ' ' || line[129] != ' '
        || strcmp(line + 130, "sys.garden.main\n") || !memcmp(line, line + 65, 64))
        return 0;
    for (int i = 0; i < 64; i++) {
        const char* digits = "0123456789abcdef";
        const char* d = strchr(digits, line[i]);
        if (!line[i] || !d)
            return 0;
        pending.source[i / 2] = (pending.source[i / 2] << 4) | (d - digits);
    }
    return 1;
}

// Same review as garden roots home and garden choose. Init rechecks
// the running build and both observed slots at the commit boundary.
static int64_t submit(int choose) {
    unsigned char request[64];
    struct sha256 digest;
    memcpy(request, choose ? pending.trial.binding : pending.source, 32);
    sha256_init(&digest);
    sha256_update(&digest, pending.installation, 16);
    if (choose)
        sha256_update(&digest, pending.current.binding, 32);
    sha256_update(&digest, request, 32);
    sha256_update(&digest, &pending.current, sizeof pending.current);
    sha256_update(&digest, &pending.trial, sizeof pending.trial);
    sha256_final(&digest, request + 32);
    return ask(choose ? AGENT_CHOOSE : AGENT_STAGE_SOURCE, request, sizeof request, NULL, NULL);
}

void review_key(void) {
    uint64_t stamp;
    uint64_t key = physical_key(&stamp);
    if (key == KEY_F12) {
        if (action != CLOSED)
            return toggle();
        action = NOTICE;
        pending = (struct review){ 0 };
        if (ask(AGENT_ROOTS, NULL, 0, &pending, NULL) != 3)
            return screen("Review unavailable", "Start a confirmed development desktop.");
        if (!memcmp(pending.proposal, (unsigned char[32]){ 0 }, 32))
            return screen("No request", "In Home, use this system on This instance first.");
        if (!resolve())
            return screen(
                "Cannot resolve the requested desktop",
                "Check the commit and request review again.");
        action = PREPARE;
        screen(
            "Review desktop", "F11   Prepare this revision locally. Keep the current boot choice.");
        return;
    }
    if (hidden || stamp <= visible)
        return;
    if (action == PREPARE && key == KEY_F11) {
        action = NOTICE;
        screen("Preparing on this Pi", "Close to work in Home. Reopen review to check the build.");
        preparing = 1;
        int64_t result = submit(0);
        preparing = 0;
        struct review after = { 0 };
        if (result || ask(AGENT_ROOTS, NULL, 0, &after, NULL) != 3
            || memcmp(after.installation, pending.installation, 16)
            || memcmp(&after.current, &pending.current, sizeof after.current)
            || after.trial.state != SYS_BOOT_SLOT_ROOT
            || memcmp(after.trial.root, pending.source, 32))
        {
            fprintf(stderr, "operator: stage returned %lld\n", (long long)result);
            if (result == INIT_E_COMPILER)
                return screen("Compiler unavailable", "Restart Garden before trying again.");
            if (!result || result == INIT_E_CHANGED)
                return screen(
                    "Installation changed", "Check the selection and start a new review.");
            return screen(
                "Could not prepare this revision", "Check the source and start a new review.");
        }
        pending.trial = after.trial;
        if (!memcmp(pending.trial.binding, pending.current.binding, 32))
            return screen("Already running this build", "The boot choice is unchanged.");
        action = CHOOSE;
        screen("Review prepared desktop", "F10   Use this exact build on the next Garden start.");
    } else if (action == CHOOSE && key == KEY_F10) {
        action = NOTICE;
        int64_t result = submit(1);
        if (result)
            return screen("Choice refused", "Start a new review.");
        screen("Choice saved", "Restart Garden to use the prepared desktop.");
    }
}

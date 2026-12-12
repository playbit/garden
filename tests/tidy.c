/* tests/tidy: the cell beside tests/hoard. At the hoard's knock, while the
 * hoard holds its share of the block pool dirty, it writes a space of as
 * many blocks as the pool has huge units, a byte in each and a commit
 * every 32, and reads every block back: a load evicts its own clean
 * blocks, and nothing of the hoard's. It answers, and waits until the
 * hoard has gone; then a cell it spawns does the same: a cell started
 * after the hoard's end has the pool. Its exit code is 0 when both did. */
#include "cell/cell.h"

#define BLOCKS (SYS_BLOCK_POOL_LEAST / SYS_BLOCK_SIZE) /* 512: the pool of 2,048 MiB */
#define BATCH  32
#define SAY(s) cell_write(s, sizeof s - 1)

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

/* The oldest unread event that is not a COMMITTED: the rounds commit
 * without SYNC, and each flush that makes one durable says so; nor the
 * READY or ENDED of the cell it spawns, on its Cell handle. */
static const struct sys_event* event(void) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_COMMITTED && e->kind != SYS_EVENT_READY
            && e->kind != SYS_EVENT_ENDED)
        {
            return e;
        }
        cell_event_done();
    }
}

/* A pull with a credit on the boot Channel, before each wait for the
 * hoard: its next message, or CLOSED once it has gone, which a cell
 * standing there or with no credit never hears (docs/mailbox.md 2). The
 * hoard may be gone before the pull: the pull is then SYS_E_CLOSED, with
 * the CLOSED on the CQ. A message already queued is taken by the pull,
 * which leaves no credit (docs/mailbox.md 4). */
static void pull(int64_t boot_cap) {
    int64_t r = hcall(SYS_OP_MSG_RECV, (uint64_t)boot_cap, 1, 0, 0, 0, 0);
    if (r < 0 && r != SYS_E_CLOSED) {
        SAY("tidy: FAILED: its pull on the boot Channel was refused\n");
        cell_exit(1);
    }
}

/* A space of BLOCKS blocks written, BATCH blocks to a commit, read back
 * and closed. Every access is served or Bedrock ends the cell. */
static int round(void) {
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), BLOCKS, 0, id);
    uint8_t* p = h > 0 ? cell_space_map(h, 0, BLOCKS) : NULL;
    if (p == NULL) {
        return 0;
    }
    for (uint64_t b = 0; b < BLOCKS; b++) {
        p[b * SYS_BLOCK_SIZE] = (uint8_t)(b | 1);
        if ((b + 1) % BATCH == 0 && cell_commit(&h, 1, 0) <= 0) {
            return 0;
        }
    }
    for (uint64_t b = 0; b < BLOCKS; b++) {
        if (((volatile uint8_t*)p)[b * SYS_BLOCK_SIZE] != (uint8_t)(b | 1)) {
            return 0;
        }
    }
    return cell_space_close(h) == 0;
}

/* Entry 1: a round, and the answer on the SEND end of its first message. */
static void after(void) {
    const struct sys_event* e = event();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 1) {
        SAY("tidy: FAILED: the cell for its second round got no Channel to answer on\n");
        cell_exit(1);
    }
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    int ok = round();
    put_str(
        ok ? "tidy: a cell after the hoard's end wrote, committed and read 512 blocks\n"
           : "tidy: FAILED: a cell after the hoard's end could not write its blocks\n");
    (void)cell_msg_send(out, ok ? "y" : "n", 1, NULL, 0, 0);
    cell_exit(ok ? 0 : 1);
}

/* A cell of entry 1 to its end: 1 when it said it did its round; an end
 * without an answer, Bedrock's, is a CLOSED. */
static int round_after(void) {
    int64_t send;
    int64_t recv = cell_channel_create(
        1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &send);
    if (recv <= 0 || hcall(SYS_OP_MSG_RECV, (uint64_t)recv, 1, 0, 0, 0, 0) != 1) {
        SAY("tidy: FAILED: a Channel to the cell for its second round\n");
        return 0;
    }
    int64_t cell = cell_fork(1, NULL, 0, &send, 1);
    if (cell <= 0) {
        SAY("tidy: FAILED: the spawn of the cell for its second round\n");
        return 0;
    }
    const struct sys_event* e = event();
    int said = e->kind == SYS_EVENT_MESSAGE && e->size == 1 && e->payload[0] == 'y';
    cell_event_done();
    if (!said) {
        SAY("tidy: FAILED: the cell it spawned for its second round was ended\n");
        return 0;
    }
    /* Until that cell has exited, since tidy's own exit would end it: a
     * pull with a credit hears the close its end makes. */
    (void)hcall(SYS_OP_MSG_RECV, (uint64_t)recv, 1, 0, 0, 0, 0);
    (void)event();
    cell_event_done();
    return 1;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        after();
    }
    int64_t boot_cap = (int64_t)boot->boot_cap;
    if (boot_cap == 0) {
        SAY("tidy: no hoard beside it\n");
        cell_exit(1);
    }
    pull(boot_cap);
    const struct sys_event* e = cell_event_wait();
    int                     knock = e->kind == SYS_EVENT_MESSAGE;
    cell_event_done();
    if (!knock) {
        SAY("tidy: FAILED: the hoard's end before its knock\n");
        cell_exit(1);
    }
    /* A knock that came while tidy still stood on the Channel, before its
     * pull, was on its CQ at the send and left the credit outstanding. It
     * is cleared, so that the hoard's end makes one CLOSED: with the credit
     * left, an end before the next pull would make one through the credit
     * and the pull one more. */
    if (hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)boot_cap, 0, 0, 0, 0, 0) != 0) {
        SAY("tidy: FAILED: its credit on the boot Channel cleared\n");
        cell_exit(1);
    }
    int ok = round();
    put_str(
        ok ? "tidy: wrote, committed and read 512 blocks beside the hoard's share\n"
           : "tidy: FAILED: could not write its blocks beside the hoard\n");
    if (!ok) {
        cell_exit(1);
    }
    if (cell_msg_send(boot_cap, "y", 1, NULL, 0, 0) != 0) {
        SAY("tidy: FAILED: its answer to the hoard's knock\n");
        cell_exit(1);
    }
    /* The hoard stores past its share as soon as it has the answer, so it
     * may be gone before this pull. */
    pull(boot_cap);
    e = event();
    int gone = e->kind == SYS_EVENT_CLOSED;
    cell_event_done();
    put_str(
        gone ? "tidy: the hoard has gone\n" : "tidy: the hoard knocked again, holding the pool\n");
    cell_exit(round_after() ? 0 : 1);
}

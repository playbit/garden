/* apps/board: a message board in the heap and a photo per post in a space
 * of its own (docs/m2.md 6; acceptance 5 and 6). The heap holds a graph
 * of records with pointers both ways: the board, its owner, the messages.
 * Each message names its photo by id, since no pointer may leave the
 * heap. Every boot posts one message with a fresh 64 MiB photo, commits
 * board and photo in one transaction without SYNC, waits for the event
 * that says it is on the drive, walks the graph opening every photo, and
 * checks that a READ-only capability to the heap cannot commit. With
 * three messages it also edits one byte of the oldest photo and commits
 * that alone with SYNC: one block. */
#include "cell/cell.h"

#define PHOTO_BLOCKS 32 /* 64 MiB */
#define PHOTO_WORDS  (PHOTO_BLOCKS * SYS_BLOCK_SIZE / 2)
#define SAY(s)       cell_write(s, sizeof s - 1)

struct account {
    char            name[32];
    struct message* latest;
};
struct message {
    struct account* by;
    struct message* next;
    uint64_t        photo[2];
    char            text[64];
};
struct board {
    struct account* owner;
    struct message* newest;
    uint64_t        messages;
};

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

/* The oldest unread COMMITTED event whose generation covers tx, waiting
 * for it; events of other kinds before it are released. */
static void wait_durable(int64_t tx) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        int                     durable =
            e->kind == SYS_EVENT_COMMITTED && *(const uint64_t*)e->payload >= (uint64_t)tx;
        cell_event_done();
        if (durable) {
            return;
        }
    }
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t       heap = (int64_t)boot->heap;
    struct board* b = cell_root();
    if (b == NULL) { /* the first run: the root record and one account */
        b = cell_palloc(sizeof *b);
        b->owner = cell_palloc(sizeof *b->owner);
        memcpy(b->owner->name, "rasmus", 7);
        cell_set_root(b);
    }
    /* A photo: a space of its own, mapped where the runtime likes. */
    uint64_t id[2];
    int64_t  photo = cell_space_create(PHOTO_BLOCKS, 0, id);
    cell_assert(photo > 0);
    uint16_t* raw = cell_space_map(photo, 0, PHOTO_BLOCKS);
    cell_assert(raw != NULL);
    for (uint64_t i = 0; i < PHOTO_WORDS; i++) {
        raw[i] = (uint16_t)(i * 7 + b->messages); /* the sensor */
    }
    struct message* m = cell_palloc(sizeof *m); /* the post: pointers in both directions */
    m->by = b->owner;
    m->next = b->newest;
    b->newest = m;
    b->owner->latest = m;
    memcpy(m->photo, id, sizeof id);
    memcpy(m->text, "from the camera", 16);
    b->messages++;

    /* Board and photo together, or neither. Without SYNC the doorbell
     * returns once the revisions are written; the bytes are fixed at that
     * point and the cell may go on writing. The event says when they are
     * on the drive. */
    int64_t both[2] = { heap, photo };
    int64_t tx = cell_commit(both, 2, 0);
    cell_assert(tx > 0);
    wait_durable(tx);
    cell_assert(cell_space_close(photo) == 0);

    /* Walking the graph is walking pointers. Each photo opens by the id
     * its message holds. */
    uint64_t        photos = 0;
    struct message* oldest = NULL;
    for (m = b->newest; m != NULL; m = m->next) {
        int64_t         p = cell_space_open(m->photo);
        const uint16_t* bytes = cell_space_map(p, 0, 1); /* the first block is enough to check */
        cell_assert(p > 0 && bytes != NULL && bytes[0] == (uint16_t)(bytes[1] - 7));
        SAY("board: ");
        put_str(m->by->name);
        SAY(": ");
        put_str(m->text);
        SAY("\n");
        cell_assert(cell_space_close(p) == 0);
        photos++;
        oldest = m;
    }
    cell_assert(oldest == b->owner->latest || b->messages > 1);

    /* A READ-only capability to the heap, as another cell would get it:
     * it cannot commit. */
    int64_t b1;
    int64_t b0 = cell_channel_create(&b1);
    cell_assert(b0 > 0 && cell_msg_send(b0, NULL, 0, heap, SYS_RIGHT_READ) == 0);
    const struct sys_event* e = cell_event_wait();
    int64_t                 ro = (int64_t)e->cap;
    cell_assert(e->kind == SYS_EVENT_MESSAGE && ro > 0);
    cell_event_done();
    cell_assert(cell_commit(&ro, 1, 0) == SYS_E_RIGHTS);
    SAY("board: ");
    put_u64(b->messages);
    SAY(" messages, ");
    put_u64(photos);
    SAY(" photos open and check\n");

    /* With three messages: one byte of the oldest photo, in a word the
     * walk does not check, and that photo alone with SYNC: one block. */
    if (b->messages == 3) {
        int64_t   p = cell_space_open(oldest->photo);
        uint16_t* edit = cell_space_map(p, 0, 1);
        cell_assert(p > 0 && edit != NULL);
        edit[100] ^= 1;
        tx = cell_commit(&p, 1, SYS_COMMIT_SYNC);
        cell_assert(tx > 0 && cell_space_close(p) == 0);
        SAY("board: one byte of the oldest photo edited and committed with SYNC\n");
    }
}

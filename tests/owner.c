/* tests/owner: a space's owner and its birth (docs/store_plan.md 13, 3b).
 * Alone, on the first boot of a store: a space made under the default
 * store and dropped before a commit named it, found by no id from then on,
 * and the same behind 40 new spaces held; one made under the store,
 * opened through it by its id and refused through the heap, left named
 * by no commit; one made under the store, written and committed with the
 * heap's root record, which keeps the ids; a space under a space that is
 * new itself, refused a commit without its owner and born with it
 * (decision 31); a commit that only gives birth, whose generation a later
 * COMMITTED reaches; and one whose new owner was let go of, shed by the
 * walk and refused a commit. Alone on a later boot: the committed one
 * opened through the store, its byte as written, refused through the
 * heap; the two no commit named found by no id; and the space under a
 * space opened through its owner, which opens through the store, and
 * refused through the store. Beside a second binary on the boot Channel,
 * a copy of this one under another name, so that its heap and its store
 * are its own: each sends the other the id of a space of its own and a
 * READ clone of it, and the id is refused through each of the receiver's
 * spaces and by the id alone, while the clone reads and does not commit.
 *   ./run.sh _build/tests/owner.bin                 three boots: create, retire, verify
 *   cp _build/tests/owner.bin _build/owner2.bin
 *   ./run.sh incognito=1 _build/tests/owner.bin _build/owner2.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define BYTE   42 /* what the committed space holds at its first byte */
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

struct record {
    uint64_t dropped[2]; /* made and dropped before a commit */
    uint64_t left[2];    /* made, opened, named by no commit */
    uint64_t kept[2];    /* committed */
    uint64_t outer[2];   /* born with the space under it */
    uint64_t inner[2];   /* under outer */
    uint64_t boots;
};

static void fail(const char* what) {
    SAY("owner: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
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

/* SPACE_OPEN of an id kept in the heap, which crosses to Bedrock from RAM. */
static int64_t open_id(int64_t owner, const uint64_t kept[2]) {
    uint64_t id[2];
    memcpy(id, kept, sizeof id);
    return cell_space_open(owner, id);
}

/* The first boot: the three spaces, their ids into the record. */
static void first(int64_t heap, int64_t store, struct record* r) {
    uint64_t id[2];
    int64_t  h = cell_space_create(store, 1, 0, id);
    EXPECT(h > 0, "a space under the store");
    memcpy(r->dropped, id, sizeof id);
    EXPECT(cell_cap_drop(h) == 0, "its handle drops");
    EXPECT(open_id(store, r->dropped) == SYS_E_INVALID, "a dropped new space found by its id");
    SAY("owner: a space made under the store and dropped before a commit named it: found by no "
        "id\n");

    /* The same behind 40 held new spaces, which the walk looks at first. */
    int64_t behind = cell_space_create(store, 1, 0, id);
    EXPECT(behind > 0, "a space to drop behind others");
    uint64_t behind_id[2];
    memcpy(behind_id, id, sizeof id);
    int64_t ahead[40];
    for (uint32_t k = 0; k < 40; k++) {
        ahead[k] = cell_space_create(store, 1, 0, id);
        EXPECT(ahead[k] > 0, "a new space held ahead of it");
    }
    EXPECT(cell_cap_drop(behind) == 0, "its handle drops");
    EXPECT(open_id(store, behind_id) == SYS_E_INVALID, "a dropped new space behind 40 held");
    for (uint32_t k = 0; k < 40; k++) {
        EXPECT(cell_cap_drop(ahead[k]) == 0, "a held one drops");
    }
    SAY("owner: the same behind 40 new spaces held: found by no id at once\n");

    h = cell_space_create(store, 1, 0, id);
    EXPECT(h > 0, "a second space under the store");
    memcpy(r->left, id, sizeof id);
    int64_t again = open_id(store, r->left);
    EXPECT(again > 0 && again != h, "the space opens through the store by its id");
    struct sys_space_info info;
    uint64_t              va = cell_space_reserve(again, 1);
    EXPECT(va != 0 && cell_space_map_at(again, 0, 1, va, &info) == 0, "it maps");
    EXPECT(info.rights == (SYS_RIGHT_READ | SYS_RIGHT_WRITE), "with the store's rights");
    EXPECT(open_id(heap, r->left) == SYS_E_INVALID, "the space through the heap");
    SAY("owner: a space made under the store: opened through it by its id, with its rights; "
        "refused through the heap\n");

    int64_t kept = cell_space_create(store, 1, 0, id);
    EXPECT(kept > 0, "a third space under the store");
    memcpy(r->kept, id, sizeof id);
    uint8_t* p = cell_space_map(kept, 0, 1);
    EXPECT(p != NULL, "the third space maps");
    p[0] = BYTE;
    int64_t both[2] = { heap, kept };
    EXPECT(cell_commit(both, 2, SYS_COMMIT_SYNC) > 0, "the record and the third space commit");
    SAY("owner: a space made under the store, written and committed with the record that "
        "names it\n");

    int64_t outer = cell_space_create(store, 1, 0, id);
    EXPECT(outer > 0, "a space to own another");
    memcpy(r->outer, id, sizeof id);
    int64_t inner = cell_space_create(outer, 1, 0, id);
    EXPECT(inner > 0, "a space under a new space");
    memcpy(r->inner, id, sizeof id);
    EXPECT(cell_commit(&inner, 1, 0) == SYS_E_INVALID, "a commit of it while its owner is new");
    int64_t three[3] = { inner, outer, heap };
    int64_t synced = cell_commit(three, 3, SYS_COMMIT_SYNC);
    EXPECT(synced > 0, "a commit of it with its owner");
    SAY("owner: a space under a new space: refused a commit without its owner, born with it\n");

    /* A commit that only gives birth, without SYNC: its generation is the
     * flush's to come, which a COMMITTED reaches once the birth is on the
     * drive, not the one the drive has already. */
    int64_t born = cell_space_create(store, 1, 0, id);
    EXPECT(born > 0, "a space to give birth to alone");
    int64_t gen = cell_commit(&born, 1, 0);
    EXPECT(gen > synced, "a birth's commit names a generation past the drive's");
    uint64_t heard = 0;
    for (uint32_t k = 0; k < 16 && heard < (uint64_t)gen; k++) { /* Bound: a few events */
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_COMMITTED) {
            memcpy(&heard, e->payload, sizeof heard);
        }
        cell_event_done();
    }
    EXPECT(heard >= (uint64_t)gen, "a COMMITTED at the birth's generation");
    SAY("owner: a commit that only gives birth: its generation the next flush's, heard at its "
        "end\n");

    /* Its owner let go of, the walk marks the owner and then sheds the
     * space under it, being deleted from then on, though held. A probe
     * says when: a space made under it is refused once it is being
     * deleted, and the drop of one that is not runs a step more. */
    int64_t lost = cell_space_create(store, 1, 0, id);
    int64_t under = lost > 0 ? cell_space_create(lost, 1, 0, id) : lost;
    EXPECT(under > 0, "a space under a new space, again");
    EXPECT(cell_cap_drop(lost) == 0, "the new owner let go of");
    int64_t probe = 0;
    for (uint32_t i = 0; i < 100; i++) { /* the walk's steps a drop and a flush's end */
        probe = cell_space_create(under, 1, 0, id);
        if (probe < 0) {
            break;
        }
        EXPECT(cell_cap_drop(probe) == 0, "a probe drops");
        uint64_t until = cell_ticks() + cell_ticks_per_second() / 100;
        while (cell_ticks() < until) {} /* 10 ms: a flush may end, and its walk run */
    }
    EXPECT(probe == SYS_E_INVALID, "the space under a new owner let go of, shed by the walk");
    EXPECT(cell_commit(&under, 1, 0) == SYS_E_INVALID, "a commit of what it owned");
    SAY("owner: a space under a new space let go of, being deleted: refused a commit\n");
}

/* A later boot: the committed space there, the other two gone. */
static void later(int64_t heap, int64_t store, const struct record* r) {
    if (r->boots > 2) {
        EXPECT(open_id(store, r->kept) == SYS_E_INVALID, "retired child stayed retired");
        EXPECT(open_id(store, r->outer) == SYS_E_INVALID, "retired parent stayed retired");
        SAY("owner: restarted after retirement, old child and parent absent\n");
        return;
    }
    int64_t h = open_id(store, r->kept);
    EXPECT(h > 0, "the committed space through the store");
    const uint8_t* p = cell_space_map(h, 0, 1);
    EXPECT(p != NULL && p[0] == BYTE, "its byte as written");
    EXPECT(open_id(heap, r->kept) == SYS_E_INVALID, "the committed space through the heap");
    SAY("owner: boot ");
    put_u64(r->boots);
    SAY(": the committed space opened through the store, its byte as written; refused through "
        "the heap\n");
    EXPECT(open_id(store, r->left) == SYS_E_INVALID, "a space no commit named, by its id");
    EXPECT(open_id(store, r->dropped) == SYS_E_INVALID, "a dropped space, by its id");
    SAY("owner: the two spaces no commit named are found by no id\n");
    int64_t outer = open_id(store, r->outer);
    EXPECT(outer > 0, "the owning space through the store");
    EXPECT(open_id(outer, r->inner) > 0, "the space under it through it");
    EXPECT(open_id(store, r->inner) == SYS_E_INVALID, "the space under it through the store");
    SAY("owner: the space under a space opened through its owner, which opens through the "
        "store; refused through the store\n");
    int64_t second = open_id(store, r->kept);
    EXPECT(second > 0, "second handle");
    int64_t twice[2] = { second, h };
    EXPECT(cell_commit_delete(&h, 1, &second, 1, 0) == SYS_E_INVALID, "overlap by space");
    EXPECT(cell_commit_delete(NULL, 0, twice, 2, 0) == SYS_E_INVALID, "duplicate retirement");
    EXPECT(cell_commit_delete(NULL, 0, &store, 1, 0) == SYS_E_INVALID, "default table protected");
    EXPECT(
        cell_commit_delete(NULL, 0, &second, SYS_TX_DELETES_MAX + 1, 0) == SYS_E_INVALID,
        "delete list too long");
    int64_t ro = cell_cap_clone(h, SYS_RIGHT_READ);
    EXPECT(ro > 0 && cell_commit_delete(NULL, 0, &ro, 1, 0) == SYS_E_RIGHTS, "delete needs WRITE");
    struct sys_space_info info;
    uint64_t              base;
    int64_t               run = open_id(store, r->kept);
    EXPECT(
        run > 0 && cell_space_run(run, 1, 1, "owner run", 9, &base, &info) == 0,
        "growable mapping installed");
    EXPECT(cell_commit_delete(NULL, 0, &run, 1, 0) == SYS_E_INVALID, "cell-lifetime run retained");
    EXPECT(open_id(store, r->kept) > 0, "refusals kept the old id live");
    EXPECT(cell_commit_delete(&heap, 1, &second, 1, SYS_COMMIT_SYNC) > 0, "retire at commit");
    EXPECT(cell_cap_drop(second) == SYS_E_INVALID, "delete consumed the handle");
    EXPECT(open_id(store, r->kept) == SYS_E_INVALID, "retired id cannot open");
    EXPECT(p[0] == BYTE, "second mapping remains readable");
    EXPECT(cell_commit(&h, 1, 0) == SYS_E_INVALID, "retired space cannot publish");
    EXPECT(cell_commit_delete(NULL, 0, &outer, 1, SYS_COMMIT_SYNC) > 0, "delete-only commit");
    SAY("owner: write and unlink, delete-only commit, held mapping and refused lists passed\n");
}

/* Beside a second binary: a space of its own, committed, its id and a READ
 * clone to the other, and the other's tried. */
static void stranger(int64_t heap, int64_t store, int64_t peer) {
    uint64_t id[2];
    int64_t  mine = cell_space_create(store, 1, 0, id);
    uint8_t* p = mine > 0 ? cell_space_map(mine, 0, 1) : NULL;
    EXPECT(p != NULL, "a space of its own");
    p[0] = BYTE;
    EXPECT(cell_commit(&mine, 1, 0) > 0, "its commit");
    int64_t ro = cell_cap_clone(mine, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    EXPECT(ro > 0, "a READ clone of it");
    cell_msg_recv(peer, 1);
    EXPECT(cell_msg_send(peer, id, sizeof id, &ro, 1, 0) == 0, "the id and the clone to the other");
    const struct sys_event* e = cell_event_wait();
    for (; e->kind != SYS_EVENT_MESSAGE; e = cell_event_wait()) { /* Bound: its own COMMITTED */
        cell_event_done();
    }
    EXPECT(e->size == sizeof id && e->ncaps == 1, "the other's id and clone");
    uint64_t theirs[2];
    memcpy(theirs, e->payload, sizeof theirs);
    int64_t clone = (int64_t)e->caps[0];
    cell_event_done();
    EXPECT(cell_space_open(store, theirs) == SYS_E_INVALID, "the other's id through my store");
    EXPECT(cell_space_open(heap, theirs) == SYS_E_INVALID, "the other's id through my heap");
    EXPECT(cell_space_open(mine, theirs) == SYS_E_INVALID, "the other's id through my space");
    EXPECT(cell_space_open(0, theirs) == SYS_E_INVALID, "the other's id alone");
    SAY("owner: the other binary's space, by its id: refused through this one's store, heap and "
        "space, and by the id alone\n");
    const uint8_t* q = cell_space_map(clone, 0, 1);
    EXPECT(q != NULL && q[0] == BYTE, "the clone reads");
    EXPECT(cell_commit(&clone, 1, 0) == SYS_E_RIGHTS, "the clone commits");
    SAY("owner: its READ clone reads and does not commit\n");
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t heap = (int64_t)boot->heap;
    int64_t store = cell_store_handle();
    if (boot->boot_cap != 0) {
        stranger(heap, store, (int64_t)boot->boot_cap);
        SAY("owner: ok\n");
        return;
    }
    struct record* r = cell_root();
    if (r == NULL) {
        r = cell_palloc(sizeof *r);
        cell_set_root(r);
        r->boots = 1;
        first(heap, store, r);
    } else {
        r->boots++;
        later(heap, store, r);
        EXPECT(cell_commit(&heap, 1, 0) > 0, "the boot's count commits");
    }
    SAY("owner: ok\n");
}

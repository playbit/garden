/* tests/notes: the small real program on the key-value store (docs/kv.md 6,
 * acceptance 4), on the cell's default store. Each boot posts a note:
 * "note/<n>" holds the text and the id of a photo space of 8 blocks filled
 * with a pattern, "by/rasmus/<n>" is an index entry; one kv_commit, then
 * cell_commit of heap, store and photo together without SYNC, and the
 * event that says they are on the drive. Then a reader lists "note/" in
 * key order and opens every photo. The heap's root record holds the
 * count. With tools/corrupt.sh super newer between two boots, the
 * superblock's copy at the device's end serves and the next boot finds
 * every note; with super newer both, the next boot runs from the older
 * superblock and finds one note fewer and its photo gone with it: the
 * transaction held across three spaces. With fork=0 the boot posts into
 * forks of heap and store, and the next boot without it finds the count
 * as it was. */
#include "cell/cell.h"

#define PHOTO_BLOCKS 8 /* 16 MiB */
#define PHOTO_WORDS  (PHOTO_BLOCKS * SYS_BLOCK_SIZE / 2)
#define SAY(s)       cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

struct record {
    uint64_t notes; /* posted so far */
};

struct note {
    uint64_t photo[2];
    char     text[32];
};

static struct kv* store; /* the cell's default store */

static void fail(const char* what) {
    SAY("notes: FAILED: ");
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

/* "note/" and four digits, or "by/rasmus/" and four digits. */
static uint32_t key_of(const char* prefix, uint64_t n, uint8_t* key) {
    uint32_t k = 0;
    while (prefix[k] != 0) {
        key[k] = (uint8_t)prefix[k];
        k++;
    }
    key[k++] = (uint8_t)('0' + n / 1000 % 10);
    key[k++] = (uint8_t)('0' + n / 100 % 10);
    key[k++] = (uint8_t)('0' + n / 10 % 10);
    key[k++] = (uint8_t)('0' + n % 10);
    return k;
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

/* A photo of this note: a space of its own, filled, its id into note. */
static int64_t take_photo(uint64_t n, struct note* note) {
    uint64_t id[2];
    int64_t  photo = cell_space_create(cell_store_handle(), PHOTO_BLOCKS, 0, id);
    EXPECT(photo > 0, "the photo's space");
    uint16_t* raw = cell_space_map(photo, 0, PHOTO_BLOCKS);
    EXPECT(raw != NULL, "the photo mapped");
    for (uint64_t i = 0; i < PHOTO_WORDS; i++) {
        raw[i] = (uint16_t)(i * 7 + n); /* the sensor */
    }
    memcpy(note->photo, id, sizeof id);
    return photo;
}

/* Every note in key order, each photo opened and its first words checked:
 * the count. */
static uint64_t list(void) {
    int64_t r = kv_begin_read(store, 0);
    EXPECT(r >= 0, "a reader for the list");
    struct kv_cursor c;
    uint64_t         count = 0;
    for (int64_t ok = kv_seek(store, r, &c, (const uint8_t*)"note/", 5); ok == 0;
         ok = kv_next(store, &c))
    {
        if (c.key_len < 5 || memcmp(c.key, "note/", 5) != 0) {
            break; /* past the notes: the index */
        }
        EXPECT(c.value_len == sizeof(struct note), "a note's size");
        struct note note;
        memcpy(&note, c.value, sizeof note);
        uint64_t n = 0;
        for (uint32_t i = 5; i < c.key_len; i++) {
            n = n * 10 + (uint64_t)(c.key[i] - '0');
        }
        int64_t         p = cell_space_open(cell_store_handle(), note.photo);
        const uint16_t* words = cell_space_map(p, 0, 1);
        EXPECT(p > 0 && words != NULL, "a note's photo opens");
        EXPECT(words[0] == (uint16_t)n && words[1] == (uint16_t)(7 + n), "a photo's first words");
        EXPECT(cell_space_close(p) == 0, "a photo closes");
        uint32_t len = 0;
        while (len < sizeof note.text && note.text[len] != 0) {
            len++;
        }
        SAY("notes: ");
        cell_write(note.text, len);
        SAY("\n");
        count++;
    }
    EXPECT(kv_end_read(store, r) == 0, "the list's reader ends");
    return count;
}

void cell_main(const struct sys_boot_info* boot) {
    struct record* rec = cell_root();
    if (rec == NULL) {
        rec = cell_palloc(sizeof *rec);
        cell_set_root(rec);
    }
    store = cell_store();
    EXPECT(kv_verify(store) == 0, "the store verifies");
    SAY("notes: found ");
    put_u64(rec->notes);
    SAY(" notes\n");

    /* The post: the note, its index entry and its photo, one transaction
     * across the heap, the store and the photo's space. */
    uint64_t    n = rec->notes;
    struct note note;
    memset(&note, 0, sizeof note);
    memcpy(note.text, "note ", 5);
    note.text[5] = (char)('0' + n / 100 % 10);
    note.text[6] = (char)('0' + n / 10 % 10);
    note.text[7] = (char)('0' + n % 10);
    memcpy(note.text + 8, " from the camera", 16);
    int64_t photo = take_photo(n, &note);
    uint8_t key[32];
    int64_t w = kv_begin_write(store, 0);
    EXPECT(w == KV_WRITER, "the writer");
    EXPECT(
        kv_put(store, w, key, key_of("note/", n, key), (const uint8_t*)&note, sizeof note) == 0,
        "the note");
    EXPECT(kv_put(store, w, key, key_of("by/rasmus/", n, key), NULL, 0) == 0, "the index entry");
    EXPECT(kv_commit(store, w) > 0, "the note's kv_commit");
    rec->notes = n + 1;
    int64_t three[3] = { (int64_t)boot->heap, cell_store_handle(), photo };
    int64_t tx = cell_commit(three, 3, 0);
    EXPECT(tx > 0, "the commit of heap, store and photo");
    wait_durable(tx);
    EXPECT(cell_space_close(photo) == 0, "the photo closes");

    uint64_t count = list();
    EXPECT(count == rec->notes, "as many notes as the record says");
    SAY("notes: ");
    put_u64(count);
    SAY(" notes, ");
    put_u64(count);
    SAY(" photos open and check\n");
}

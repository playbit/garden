/* lang/index.c: the app index (docs/source.md 11; the bytes are
 * docs/store.md's, "The source graph"), in root 1 of the graph's store
 * beside the sessions: derived from the graph, one entry per app of each
 * of this Garden's refs, and never synced.
 *
 * A ref's index is the keys from "a", the ref's name and a zero byte on,
 * which no other ref's share since a name holds no zero byte. That key
 * itself holds the header: the version (4 bytes), the count of the
 * ref's entries (4) and the commit they were folded from (32). Each entry
 * adds SHA-256 of its constant's full name to the key, since a full name
 * may be longer than a key; its value is what lang/apps.c folds.
 *
 * The index is written at every advance of a ref, right after the
 * transaction of root 0 that moved it (lang/graph.c commit, lang/merge.c
 * forward and merged_store), from the apps the tree's check of the new
 * head folded; on the Mac both go to disk in one write of the store's
 * file, or neither. apps reads it when it is current, a header of its
 * version whose commit is the ref's head and whose count is the entries
 * in its range, and otherwise writes it again from a scan of the head:
 * a store from before the index, or one whose header went. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/graph_in.h"

#define INDEX_VERSION    2u  /* refold program pins with the A8g code hash */
#define INDEX_HEAD       40u /* version, count, commit */
#define INDEX_PREFIX_MAX (1u + GRAPH_NAME_MAX + 1u)
#define INDEX_KEY_MAX    (INDEX_PREFIX_MAX + 32u)

/* The ref's prefix, "a", the name and a zero byte, into key: its length. */
static uint32_t index_prefix(uint8_t key[INDEX_KEY_MAX], const char* ref) {
    uint32_t len = (uint32_t)strlen(ref);
    key[0] = KEY_APPS;
    memcpy(key + 1, ref, len);
    key[1 + len] = 0;
    return 2 + len;
}

static int by_key(const void* x, const void* y) {
    return memcmp(((const struct app_slot*)x)->key, ((const struct app_slot*)y)->key, 32);
}

/* Each app's key, SHA-256 of its full name, and the apps in the order of
 * their keys, none marked same: 1, or 0 said for an entry that is not one. */
static int index_keys(struct graph* g, struct apps* a) {
    /* Bound: the apps. */
    for (uint32_t i = 0; i < a->count; i++) {
        struct app_entry e;
        if (!apps_entry(a->slot[i].v, a->slot[i].len, &e)) {
            out_put(g->err, "lang: an app's entry is not one of version 1\n");
            return 0;
        }
        sha256(e.name, e.name_len, a->slot[i].key);
        a->slot[i].same = 0;
    }
    qsort(a->slot, a->count, sizeof a->slot[0], by_key);
    return 1;
}

/* The app of the key among the apps in the order of their keys; NULL for
 * none. */
static struct app_slot* index_find(struct apps* a, const uint8_t key[32]) {
    uint32_t lo = 0;
    uint32_t hi = a->count;
    /* Bound: the range halves each turn. */
    while (lo < hi) {
        uint32_t mid = lo + (hi - lo) / 2;
        int      c = memcmp(a->slot[mid].key, key, 32);
        if (c == 0) {
            return &a->slot[mid];
        }
        if (c < 0) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    return NULL;
}

int graph_index_put(struct graph* g, const char* ref, const uint8_t commit[32], struct apps* a) {
    uint8_t          key[INDEX_KEY_MAX];
    uint8_t          head[INDEX_HEAD];
    struct kv_cursor c;
    uint32_t         plen = index_prefix(key, ref);
    if (!index_keys(g, a)) {
        return 0;
    }
    int64_t w = kv_begin_write(g->s, 1);
    if (w < 0) {
        out_printf(
            g->err, "lang: the store has no writer for its app index (%lld)\n", (long long)w);
        return 0;
    }
    int     ok = 1;
    int64_t r = kv_seek(g->s, w, &c, key, plen);
    /* Bound: the ref's entries, each passed or deleted once. */
    while (ok && r == 0 && c.key_len >= plen && memcmp(c.key, key, plen) == 0) {
        struct app_slot* s = c.key_len == plen + 32 ? index_find(a, c.key + plen) : NULL;
        if (c.key_len == plen || s != NULL) {
            /* the header, put below; or an app's entry, kept when its bytes are */
            if (s != NULL) {
                s->same = c.value_len == s->len && memcmp(c.value, s->v, s->len) == 0;
            }
            r = kv_next(g->s, &c);
            continue;
        }
        /* gone from the tree: deleted, and the cursor, which the write
         * made stale, set again past it */
        uint8_t  at[KV_KEY_MAX];
        uint32_t at_len = c.key_len;
        memcpy(at, c.key, at_len);
        ok = kv_del(g->s, w, at, at_len) == 0;
        r = kv_seek(g->s, w, &c, at, at_len);
    }
    /* Bound: the apps. */
    for (uint32_t i = 0; ok && i < a->count; i++) {
        if (!a->slot[i].same) {
            memcpy(key + plen, a->slot[i].key, 32);
            ok = kv_put(g->s, w, key, plen + 32, a->slot[i].v, a->slot[i].len) == 0;
        }
    }
    put32(head, INDEX_VERSION);
    put32(head + 4, a->count);
    memcpy(head + 8, commit, 32);
    ok = ok && kv_put(g->s, w, key, plen, head, INDEX_HEAD) == 0;
    if (!ok || kv_commit(g->s, w) < 0) {
        out_printf(g->err, "lang: the store refused the app index of %s\n", ref);
        if (!ok) {
            kv_abort(g->s, w);
        }
        return 0;
    }
    g->changed = 1;
    return 1;
}

/* ---- apps -------------------------------------------------------------------- */

/* The head of this Garden's ref of the name, in root 0's reader: 1, or 0
 * said for no ref's name and for a ref with no commit. */
static int ref_head(struct graph* g, const char* ref, uint8_t head[32]) {
    if (!graph_handle_word(ref) || graph_unhex(ref, head)) {
        out_put3(g->err, "lang: ", ref, " is no ref's name\n");
        return 0;
    }
    int r = graph_ref_get(g, g->r0, ref, head);
    if (r == 0) {
        out_put3(g->err, "lang: no ref is named ", ref, "\n");
    }
    return r > 0;
}

/* The apps of the tree of the commit head, folded into g->apps: 0, or the
 * status said. */
static int index_scan(struct graph* g, const uint8_t head[32]) {
    struct commit c;
    uint8_t       root[32];
    if (!graph_commit_get(g, g->r0, head, &c)) {
        return 2;
    }
    memcpy(root, c.root, 32);
    int status = graph_tree_read(g, root, 0);
    return status != 0 ? status : run_apps(g->ck, g->passes, g->apps);
}

/* Whether the ref's index in root 1's reader is current for head: a
 * header of its version whose commit is head and whose count is the
 * entries of the range, which are then g->apps, its slots pointing into
 * the store, valid while the reader is open. */
static int index_current(struct graph* g, const char* ref, const uint8_t head[32]) {
    uint8_t          key[INDEX_KEY_MAX];
    const uint8_t*   v = NULL;
    struct kv_cursor c;
    struct apps*     a = g->apps;
    uint32_t         plen = index_prefix(key, ref);
    a->count = 0;
    a->used = 0;
    int64_t len = kv_get(g->s, g->r1, key, plen, &v);
    if (len != INDEX_HEAD || get32(v) != INDEX_VERSION || get32(v + 4) > APPS_MAX
        || memcmp(v + 8, head, 32) != 0)
    {
        return 0;
    }
    uint32_t count = get32(v + 4);
    /* Bound: the header and the count's entries; one more ends the walk. */
    for (int64_t r = kv_seek(g->s, g->r1, &c, key, plen);
         r == 0 && c.key_len >= plen && memcmp(c.key, key, plen) == 0;
         r = kv_next(g->s, &c))
    {
        if (c.key_len == plen) {
            continue;
        }
        if (c.key_len != plen + 32 || a->count == count) {
            return 0;
        }
        struct app_slot* s = &a->slot[a->count++];
        memset(s, 0, sizeof *s);
        s->v = c.value;
        s->len = c.value_len;
    }
    return a->count == count;
}

int graph_apps(struct graph* g, const char* ref) {
    uint8_t head[32];
    if (!graph_begin(g) || !ref_head(g, ref, head)) {
        return graph_end(g, 2);
    }
    if (!index_current(g, ref, head)) {
        int status = index_scan(g, head);
        if (status != 0) {
            return graph_end(g, status);
        }
        if (!graph_index_put(g, ref, head, g->apps)) {
            return graph_end(g, 2);
        }
    }
    return graph_end(g, apps_print(g->apps, g->out, g->err));
}

/* ---- for the model test ------------------------------------------------------- */

/* A key and a value at the end of the image: 1, or 0 said past max. */
static int image_add(
    struct graph*  g,
    uint8_t*       out,
    uint32_t       max,
    uint32_t*      len,
    const uint8_t* key,
    uint32_t       key_len,
    const uint8_t* v,
    uint32_t       v_len) {
    if ((uint64_t)*len + 6 + key_len + v_len > max) {
        out_printf(g->err, "lang: the app index's image is more than %u bytes\n", max);
        return 0;
    }
    out[*len] = (uint8_t)key_len;
    out[*len + 1] = (uint8_t)(key_len >> 8);
    memcpy(out + *len + 2, key, key_len);
    put32(out + *len + 2 + key_len, v_len);
    memcpy(out + *len + 6 + key_len, v, v_len);
    *len += 6 + key_len + v_len;
    return 1;
}

int graph_index_image(
    struct graph* g, const char* ref, int scan, uint8_t* out, uint32_t max, uint32_t* len) {
    uint8_t          key[INDEX_KEY_MAX];
    uint8_t          head[32];
    struct kv_cursor c;
    uint32_t         plen = index_prefix(key, ref);
    *len = 0;
    if (!graph_begin(g) || !ref_head(g, ref, head)) {
        return graph_end(g, 2);
    }
    if (!scan) {
        /* Bound: the ref's entries in the store. */
        for (int64_t r = kv_seek(g->s, g->r1, &c, key, plen);
             r == 0 && c.key_len >= plen && memcmp(c.key, key, plen) == 0;
             r = kv_next(g->s, &c))
        {
            if (!image_add(g, out, max, len, c.key, c.key_len, c.value, c.value_len)) {
                return graph_end(g, 2);
            }
        }
        return graph_end(g, 0);
    }
    int status = index_scan(g, head);
    if (status != 0 || !index_keys(g, g->apps)) {
        return graph_end(g, status != 0 ? status : 2);
    }
    uint8_t v[INDEX_HEAD];
    put32(v, INDEX_VERSION);
    put32(v + 4, g->apps->count);
    memcpy(v + 8, head, 32);
    if (!image_add(g, out, max, len, key, plen, v, INDEX_HEAD)) {
        return graph_end(g, 2);
    }
    /* Bound: the apps, in the order of their keys. */
    for (uint32_t i = 0; i < g->apps->count; i++) {
        const struct app_slot* s = &g->apps->slot[i];
        memcpy(key + plen, s->key, 32);
        if (!image_add(g, out, max, len, key, plen + 32, s->v, s->len)) {
            return graph_end(g, 2);
        }
    }
    return graph_end(g, 0);
}

int graph_index_drop(struct graph* g, const char* ref) {
    uint8_t key[INDEX_KEY_MAX];
    if (!graph_handle_word(ref)) {
        out_put3(g->err, "lang: ", ref, " is no ref's name\n");
        return 2;
    }
    uint32_t plen = index_prefix(key, ref);
    int64_t  w = kv_begin_write(g->s, 1);
    if (w < 0) {
        out_printf(
            g->err, "lang: the store has no writer for its app index (%lld)\n", (long long)w);
        return 2;
    }
    int64_t r = kv_del(g->s, w, key, plen);
    if (r != 0 || kv_commit(g->s, w) < 0) {
        out_printf(
            g->err,
            "lang: the store refused the deletion of %s's header (%lld)\n",
            ref,
            (long long)r);
        if (r != 0) {
            kv_abort(g->s, w);
        }
        return 2;
    }
    g->changed = 1;
    return 0;
}

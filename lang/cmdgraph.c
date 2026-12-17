/* lang/cmdgraph.c: lang graph, the source graph on the Mac (docs/source.md
 * 6, "On the Mac"; docs/lang.md 2, "The source graph"):
 *
 *   lang graph <store> <operation> [arguments]
 *
 * The store is a file that holds a key-value store's bytes (docs/store.md,
 * "The key-value store" and "The source graph"), a whole number of 2 MiB
 * blocks. A command locks <store>.lock for its length, so that several
 * agents' commands take turns, reads the store whole into a mapping that
 * may grow to the store's largest size, runs one operation and, when the
 * operation succeeded and changed the store, writes it back whole to
 * <store>.tmp and renames that over the store: a command that fails
 * changes nothing on disk. A store that does not exist is made, with
 * a random hash key and replica id, since it syncs with nothing.
 *
 * The compaction rule of docs/source.md 4, "The store's pages": a command
 * that made the store take a new block, a grown one or a free one, once
 * the store has four, compacts it before it is written.
 *
 * This file is the store's embedder (lib/kv.h): kv_host_grow has nothing
 * to do, the mapping being reserved whole, and kv_host_fail ends the
 * process. */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "lang/mirror.h"

#define STORE_BYTES ((size_t)KV_BLOCKS_MAX * KV_BLOCK_SIZE)
#define COMPACT_AT  4u /* blocks: a compaction for every 2 MiB written past them */
#define PATH_BYTES  1024u

static struct kv    store;
static struct graph graph;

int64_t kv_host_grow(struct kv* s) {
    (void)s;
    return 0;
}

_Noreturn void kv_host_fail(const char* what) {
    fprintf(stderr, "lang: the key-value store failed: %s\n", what);
    abort();
}

static int usage(void) {
    fputs(
        "usage: lang graph store open ref session | sessions | abort session\n"
        "       lang graph store put session namespace [after name] < text\n"
        "       lang graph store replace-all session namespace < text\n"
        "       lang graph store delete session name | move session name name\n"
        "       lang graph store place session name [after name] | import session dir\n"
        "       lang graph store commit session message [author]\n"
        "       lang graph store merge ref where [session] | conflicts session\n"
        "       lang graph store show where name [columns] | list where [namespace] | find where "
        "name [--refs]\n"
        "       lang graph store check where | hash where [name] | log where | diff where where\n"
        "       lang graph store export where dir [--source] | apps where [record]\n",
        stderr);
    return 2;
}

/* The text on stdin into buf: its length, or UINT32_MAX said. */
static uint32_t read_stdin(char* buf, uint32_t max) {
    size_t n = fread(buf, 1, (size_t)max + 1, stdin);
    if (ferror(stdin)) {
        fputs("lang: cannot read the text on stdin\n", stderr);
        return UINT32_MAX;
    }
    if (n > max) {
        fprintf(stderr, "lang: the text on stdin is more than %u bytes\n", max);
        return UINT32_MAX;
    }
    return (uint32_t)n;
}

/* One operation on the graph, its words at argv[0..argc): a status. */
static int operation(struct graph* g, int argc, char** argv) {
    static char text[EDIT_BYTES_MAX + 1];
    const char* op = argv[0];
    int         after = argc >= 4 && strcmp(argv[argc - 2], "after") == 0;
    if (strcmp(op, "open") == 0 && argc == 3) {
        return graph_open(g, argv[1], argv[2]);
    } else if (strcmp(op, "sessions") == 0 && argc == 1) {
        return graph_sessions(g);
    } else if (strcmp(op, "abort") == 0 && argc == 2) {
        return graph_abort(g, argv[1]);
    } else if (
        (strcmp(op, "put") == 0 && (argc == 3 || (argc == 5 && after)))
        || (strcmp(op, "replace-all") == 0 && argc == 3))
    {
        uint32_t len = read_stdin(text, EDIT_BYTES_MAX);
        if (len == UINT32_MAX) {
            return 2;
        }
        return op[0] == 'p' ? graph_put(g, argv[1], argv[2], text, len, after ? argv[4] : NULL)
                            : graph_replace_all(g, argv[1], argv[2], text, len);
    } else if (strcmp(op, "delete") == 0 && argc == 3) {
        return graph_delete(g, argv[1], argv[2]);
    } else if (strcmp(op, "move") == 0 && argc == 4) {
        return graph_move(g, argv[1], argv[2], argv[3]);
    } else if (strcmp(op, "place") == 0 && (argc == 3 || (argc == 5 && after))) {
        return graph_place(g, argv[1], argv[2], after ? argv[4] : NULL);
    } else if (strcmp(op, "import") == 0 && argc == 3) {
        return mirror_import(g, argv[1], argv[2]);
    } else if (strcmp(op, "commit") == 0 && (argc == 3 || argc == 4)) {
        return graph_commit(g, argv[1], argv[2], argc == 4 ? argv[3] : "");
    } else if (strcmp(op, "merge") == 0 && (argc == 3 || argc == 4)) {
        return graph_merge(g, argv[1], argv[2], argc == 4 ? argv[3] : NULL);
    } else if (strcmp(op, "conflicts") == 0 && argc == 2) {
        return graph_conflicts(g, argv[1]);
    } else if (strcmp(op, "show") == 0 && (argc == 3 || argc == 4)) {
        uint32_t columns = argc == 4 ? fmt_columns(argv[3]) : 0;
        if (argc == 4 && columns == 0) {
            fprintf(
                stderr,
                "lang: a width is %u to %u columns, not %s\n",
                FMT_COLUMNS_MIN,
                FMT_COLUMNS_MAX,
                argv[3]);
            return 2;
        }
        return graph_show(g, argv[1], argv[2], columns);
    } else if (strcmp(op, "list") == 0 && (argc == 2 || argc == 3)) {
        return graph_list(g, argv[1], argc == 3 ? argv[2] : NULL);
    } else if (strcmp(op, "find") == 0 && (argc == 3 || (argc == 4 && !strcmp(argv[3], "--refs"))))
    {
        return graph_find(g, argv[1], argv[2], argc == 4);
    } else if (strcmp(op, "check") == 0 && argc == 2) {
        return graph_check(g, argv[1]);
    } else if (strcmp(op, "hash") == 0 && (argc == 2 || argc == 3)) {
        return graph_hash(g, argv[1], argc == 3 ? argv[2] : "");
    } else if (strcmp(op, "log") == 0 && argc == 2) {
        return graph_log(g, argv[1]);
    } else if (strcmp(op, "diff") == 0 && argc == 3) {
        return graph_diff(g, argv[1], argv[2]);
    } else if (
        strcmp(op, "export") == 0 && (argc == 3 || (argc == 4 && !strcmp(argv[3], "--source"))))
    {
        return mirror_export(
            g, argv[1], argv[2], argc == 4 ? GRAPH_EXPORT_SOURCE : GRAPH_EXPORT_MIRROR);
    } else if (strcmp(op, "apps") == 0 && (argc == 2 || (argc == 3 && *argv[2]))) {
        return graph_apps(g, argv[1], argc == 3 ? argv[2] : "");
    }
    return usage();
}

/* The store's file into the mapping at base: its blocks, 0 for none, or
 * UINT32_MAX said. */
static uint32_t store_read(const char* path, uint8_t* base) {
    int fd = open(path, O_RDONLY);
    if (fd < 0 && errno == ENOENT) {
        return 0;
    }
    if (fd < 0) {
        fprintf(stderr, "lang: cannot open %s\n", path);
        return UINT32_MAX;
    }
    struct stat sb;
    /* a file of no bytes is no store, which only a file that is not there
     * makes */
    if (fstat(fd, &sb) != 0 || sb.st_size == 0 || sb.st_size % KV_BLOCK_SIZE != 0
        || (size_t)sb.st_size > STORE_BYTES)
    {
        fprintf(
            stderr,
            "lang: %s is not a whole number of %u-byte blocks, 1 to %u\n",
            path,
            KV_BLOCK_SIZE,
            KV_BLOCKS_MAX);
        close(fd);
        return UINT32_MAX;
    }
    size_t done = 0;
    /* Bound: each turn reads some of the file's bytes or ends. */
    while (done < (size_t)sb.st_size) {
        ssize_t n = read(fd, base + done, (size_t)sb.st_size - done);
        if (n <= 0) {
            fprintf(stderr, "lang: cannot read %s\n", path);
            close(fd);
            return UINT32_MAX;
        }
        done += (size_t)n;
    }
    close(fd);
    return (uint32_t)(sb.st_size / KV_BLOCK_SIZE);
}

/* The store's blocks to <path>.tmp, then renamed over path. */
static int store_write(const char* path, const uint8_t* base, uint32_t blocks) {
    char tmp[PATH_BYTES];
    snprintf(tmp, sizeof tmp, "%s.tmp", path);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0666);
    if (fd < 0) {
        fprintf(stderr, "lang: cannot write %s\n", tmp);
        return 0;
    }
    size_t len = (size_t)blocks * KV_BLOCK_SIZE;
    size_t done = 0;
    /* Bound: each turn writes some of the bytes or ends. */
    while (done < len) {
        ssize_t n = write(fd, base + done, len - done);
        if (n <= 0) {
            break;
        }
        done += (size_t)n;
    }
    if (done != len || fsync(fd) != 0 || close(fd) != 0 || rename(tmp, path) != 0) {
        fprintf(stderr, "lang: cannot write %s\n", path);
        unlink(tmp);
        return 0;
    }
    /* the rename in the directory that holds it written out too, as
     * fsync does it: past a crash of lang or of the Mac's system, not a
     * loss of power, which on macOS only F_FULLFSYNC is */
    char        dir[PATH_BYTES];
    const char* slash = strrchr(path, '/');
    snprintf(
        dir,
        sizeof dir,
        "%.*s",
        slash != NULL ? (int)(slash - path) : 1,
        slash != NULL ? path : ".");
    int dfd = open(dir[0] != 0 ? dir : "/", O_RDONLY);
    if (dfd < 0 || fsync(dfd) != 0) {
        fprintf(stderr, "lang: cannot make the rename of %s durable\n", path);
        if (dfd >= 0) {
            close(dfd);
        }
        return 0;
    }
    close(dfd);
    return 1;
}

/* A new store's hash key and replica id, random. */
static int store_make(struct graph* g) {
    uint8_t  key[32];
    uint64_t replica = 0;
    arc4random_buf(key, sizeof key);
    arc4random_buf(&replica, sizeof replica);
    return graph_make(g, key, replica);
}

/* The compaction rule, after an operation that changed the store. */
static int store_compact(struct kv* s, const struct kv_stat* before) {
    struct kv_stat after;
    kv_stat(s, &after);
    int took = after.blocks > before->blocks || after.free_blocks < before->free_blocks;
    if (!took || after.blocks < COMPACT_AT) {
        return 1;
    }
    int64_t r = kv_compact(s);
    if (r < 0) {
        fprintf(stderr, "lang: the store's compaction failed (%lld)\n", (long long)r);
        return 0;
    }
    return 1;
}

int graph_main(int argc, char** argv, struct out* out, struct out* err) {
    if (argc < 4) {
        return usage();
    }
    const char* path = argv[2];
    char        lock[PATH_BYTES];
    if ((size_t)snprintf(lock, sizeof lock, "%s.lock", path) >= sizeof lock) {
        fprintf(stderr, "lang: %s: a path longer than %u bytes\n", path, PATH_BYTES - 6);
        return 2;
    }
    int lock_fd = open(lock, O_RDWR | O_CREAT, 0666);
    if (lock_fd < 0 || flock(lock_fd, LOCK_EX) != 0) {
        fprintf(stderr, "lang: cannot lock %s\n", lock);
        return 2;
    }
    uint8_t* base = mmap(NULL, STORE_BYTES, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    char*    work = malloc(graph_work_bytes());
    if (base == MAP_FAILED || work == NULL) {
        fputs("lang: out of memory\n", stderr);
        return 2;
    }
    uint32_t blocks = store_read(path, base);
    if (blocks == UINT32_MAX) {
        return 2;
    }
    int64_t r = kv_open(&store, base, blocks == 0 ? 1 : blocks, KV_BLOCKS_MAX, 1, 0);
    if (r != 0) {
        fprintf(stderr, "lang: %s is not a key-value store (%lld)\n", path, (long long)r);
        return 2;
    }
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    graph_attach(
        &graph,
        &store,
        work,
        kvt_now_ms((uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec),
        out,
        err);
    struct kv_stat before;
    kv_stat(&store, &before);
    int status = blocks == 0 ? store_make(&graph) : graph_valid(&graph);
    if (status == 0) {
        status = operation(&graph, argc - 3, argv + 3);
    }
    /* A command is whole or nothing: one that failed, a commit whose session
     * could not follow its ref or a usage error on a store that did not
     * exist, leaves the file as it was. */
    if (graph.changed && (status == 0 || status == 3)) {
        if (!store_compact(&store, &before) || !store_write(path, base, store.blocks)) {
            status = 2;
        }
    }
    free(work);
    close(lock_fd); /* the lock goes with it */
    return status;
}

/* tests/sim/replicas.c: explore what replicas of one project do with
 * concurrent saves, publications, closes and copies of branches, records
 * that arrive late, twice or in another order, records that no device would
 * write, and power that goes in the middle of a write (docs/sim.md,
 * "Replicas"). Some scenarios have filesystems without branches.
 *
 *   replicas run|orders|stops <scenario>
 *   replicas explore <first seed> <seeds>
 *   replicas check <scenario>...
 *
 * Each device is a process that runs the filesystem as it ships
 * (tests/sim/replica.g) over a store of its own (tests/sim/replica_cell.c).
 * A scenario is a list of operations, one a line. After each one the device
 * says all that a person could see, and the checks below compare that with
 * what it said before, with what other devices say and with the records in
 * its store. There is no second model of the filesystem here.
 *
 * replicas-small is the same with small limits, which the devices say. An
 * operation may answer Full if by what they show there is no room for it. */
#include "tests/sim/replicas.h"

#include <errno.h>
#include <setjmp.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "cell/sys.h"
#include "lib/sha256.h"

#define DEVICES    3
#define OTHER      DEVICES /* not a device here, but the project that copies come from */
#define OPS_MAX    96
#define SAVES_MAX  512 /* the records of a scenario */
#define SETS       (SAVES_MAX / 64)
#define BRANCHES   64
#define REGISTERS  4
#define ORDERS_MAX 10000 /* of a kept scenario, for a minute at most */
#define SLOTS      2
#define MAIN       INT64_MAX /* std.fs.MAIN */
#define PARTS_MAX  8         /* processes that share the work */
#define BAD_MAX    5         /* failures after which a process stops */
#define FACTS_MAX  4096      /* the revisions seen in a scenario */
#define LACKS_MAX  64        /* contents that a device heard were given up */
#define ADDED      720       /* a stop from here on is explore_stops', at write 0 to 23 */

/* ---- scenarios ---- */

enum kind {
    SAVE,
    FORK,
    PUBLISH,
    CLOSE,
    RENAME,
    REMOVE,
    MOVE,
    COPY,
    BRING,
    KIND,
    LOOK,
    LATE,
    JOIN,
    HOLD,
    PIN,
    WRITE,
    EDIT,
    CREATE,
    FINISH,
    AWAIT,
    ARRIVE,
    FORGE,
    RELEASE,
    COLLECT,
    SEND,
    SYNC,
    LIE,
    RESTART,
    CUT,
    REFUSE,
    KINDS
};

/* What each argument is: a branch, a new branch's name, a path, a value, a
 * register that keeps a revision, a slot that keeps a session, a device or
 * a plain number, larger for a lie. */
static const struct {
    const char* word;
    const char* args;
    uint32_t    weight;
} shape[KINDS] = {
    [SAVE] = { "save", "bpv", 30 },       [FORK] = { "fork", "nr", 14 },
    [PUBLISH] = { "publish", "brr", 10 }, [CLOSE] = { "close", "b", 8 },
    [RENAME] = { "rename", "bn", 4 },     [REMOVE] = { "remove", "bp", 3 },
    [MOVE] = { "move", "bpp", 4 },        [COPY] = { "copy", "bpp", 4 },
    [BRING] = { "bring", "bpb", 5 },      [KIND] = { "kind", "bpv", 3 },
    [LOOK] = { "look", "br", 16 },        [LATE] = { "late", "r", 4 },
    [JOIN] = { "join", "rr", 3 },         [HOLD] = { "hold", "sb", 3 },
    [PIN] = { "pin", "sr", 3 },           [WRITE] = { "write", "spv", 4 },
    [EDIT] = { "edit", "sp", 6 },         [CREATE] = { "create", "sp", 3 },
    [FINISH] = { "finish", "sv", 4 },     [AWAIT] = { "await", "sp", 6 },
    [ARRIVE] = { "arrive", "sv", 4 },     [FORGE] = { "forge", "si", 2 },
    [RELEASE] = { "release", "s", 1 },    [COLLECT] = { "collect", "", 3 },
    [SEND] = { "send", "di", 24 },        [SYNC] = { "sync", "di", 8 },
    [LIE] = { "lie", "dil", 60 },         [RESTART] = { "restart", "", 4 },
    [CUT] = { "cut", "ii", 12 },          [REFUSE] = { "refuse", "ii", 6 },
};

static const char* const names[] = { "Main", "Anna", "Ben", "Cleo", "Dee" };
static const char* const paths[] = { "a", "b", "c", "d/a", "d/b", "e/a", "d", "e" };
#define NAMES 5
#define PATHS 8

struct op {
    int32_t kind, dev;
    int32_t arg[3];
};
struct scenario {
    bool      plain; /* the filesystems here have no branches, and so only Main */
    int       count;
    struct op op[OPS_MAX];
};

static bool plain; /* so it is in this scenario */

/* What only a project can do. Records that no device wrote are made up from a
 * project's. */
static bool of_branches(int kind) {
    return kind == FORK || kind == PUBLISH || kind == CLOSE || kind == RENAME || kind == LOOK
        || kind == LATE || kind == JOIN || kind == PIN || kind == LIE;
}

static int32_t limit(char type) {
    switch (type) {
        case 'b': return 2 * NAMES; /* the second half: one that had its name changed by a clash */
        case 'n': return NAMES;
        case 'p': return PATHS;
        case 'r': return REGISTERS;
        case 's': return SLOTS;
        case 'd': return DEVICES;
        case 'l': return 100000;
        default:  return 1000;
    }
}

static void op_text(const struct op* o, char* out, size_t size) {
    int n = snprintf(out, size, "%d %s", o->dev, shape[o->kind].word);
    for (int i = 0; shape[o->kind].args[i]; i++) {
        int32_t v = o->arg[i];
        char    word[32];
        switch (shape[o->kind].args[i]) {
            case 'b':
            case 'n':
                snprintf(word, sizeof word, "%s%s", v < NAMES ? "" : "~", names[v % NAMES]);
                break;
            case 'p': snprintf(word, sizeof word, "%s", paths[v]); break;
            case 'r': snprintf(word, sizeof word, "r%d", v); break;
            case 's': snprintf(word, sizeof word, "s%d", v); break;
            default:  snprintf(word, sizeof word, "%d", v); break;
        }
        n += snprintf(out + n, size - (size_t)n, " %s", word);
    }
}

static int32_t word_value(char type, const char* word) {
    if (type == 'b' || type == 'n')
        for (int i = 0; i < NAMES; i++)
            if (!strcmp(word + (*word == '~'), names[i]))
                return i + (*word == '~' ? NAMES : 0);
    if (type == 'p')
        for (int i = 0; i < PATHS; i++)
            if (!strcmp(word, paths[i]))
                return i;
    if (type == 'r' || type == 's')
        word += *word == type;
    char* end;
    long  v = strtol(word, &end, 10);
    return *word && !*end && v >= 0 && v < limit(type) && !strchr("bnp", type) ? (int32_t)v : -1;
}

static bool op_parse(char* line, struct op* o) {
    char* at = NULL;
    char* word = strtok_r(line, " \n", &at);
    *o = (struct op){ .kind = -1, .dev = word ? word_value('d', word) : -1 };
    word = strtok_r(NULL, " \n", &at);
    for (int k = 0; word && k < KINDS; k++)
        if (!strcmp(word, shape[k].word))
            o->kind = k;
    if (o->dev < 0 || o->kind < 0)
        return false;
    for (int i = 0; shape[o->kind].args[i]; i++) {
        word = strtok_r(NULL, " \n", &at);
        if (!word || (o->arg[i] = word_value(shape[o->kind].args[i], word)) < 0)
            return false;
    }
    return !strtok_r(NULL, " \n", &at);
}

/* ---- failure ---- */

static jmp_buf failed;
static char    failure[ANSWER_MAX];
static bool    talk; /* say each operation and its answer */

/* The message up to its first colon names the check. Reduction keeps it. */
static _Noreturn __attribute__((format(printf, 1, 2))) void fail(const char* format, ...) {
    va_list args;
    va_start(args, format);
    vsnprintf(failure, sizeof failure, format, args);
    va_end(args);
    longjmp(failed, 1);
}

/* ---- records ---- */

/* A record that some device wrote, known by its stamp. */
struct save {
    uint8_t stamp[24];
    int64_t branch, file; /* branch 0 for an event of the catalogue */
};
static struct save saves[SAVES_MAX];
static int         save_count;

struct set {
    uint64_t bits[SETS];
};
static const struct set none;

static bool set_has(const struct set* s, int i) {
    return s->bits[i / 64] >> (i % 64) & 1;
}
static void set_add(struct set* s, int i) {
    s->bits[i / 64] |= UINT64_C(1) << (i % 64);
}
static void set_join(struct set* s, const struct set* t) {
    for (int i = 0; i < SETS; i++)
        s->bits[i] |= t->bits[i];
}
static bool set_within(const struct set* s, const struct set* t) {
    for (int i = 0; i < SETS; i++)
        if (s->bits[i] & ~t->bits[i])
            return false;
    return true;
}
static int set_size(const struct set* s) {
    int n = 0;
    for (int i = 0; i < SETS; i++)
        n += __builtin_popcountll(s->bits[i]);
    return n;
}
static bool set_any(const struct set* s) {
    return memcmp(s, &none, sizeof none) != 0;
}
static bool set_meets(const struct set* s, const struct set* t) {
    for (int i = 0; i < SETS; i++)
        if (s->bits[i] & t->bits[i])
            return true;
    return false;
}
static bool set_equal(const struct set* s, const struct set* t) {
    return !memcmp(s, t, sizeof *s);
}

static int64_t word_at(const uint8_t* p) {
    int64_t v;
    memcpy(&v, p, sizeof v);
    return v;
}

static int save_find(const uint8_t stamp[24]) {
    for (int i = 0; i < save_count; i++)
        if (!memcmp(saves[i].stamp, stamp, 24))
            return i;
    return -1;
}

/* How a record is laid out, as 7 or 8. One in a project says so at its end, after
 * the branch. */
static uint32_t form_of(const uint8_t* bytes, uint32_t size) {
    uint32_t form = bytes[7] - '0';
    if (form == 9)
        memcpy(&form, bytes + size - 4, 4);
    return form;
}

static int save_known(const uint8_t* bytes, uint32_t size) {
    int i = save_find(bytes + 40);
    if (i >= 0)
        return i;
    if (save_count == SAVES_MAX)
        fail("limit: too many records");
    struct save* s = &saves[save_count];
    memcpy(s->stamp, bytes + 40, 24);
    s->branch = plain ? MAIN : word_at(bytes + size - 24);
    s->file = word_at(bytes + (form_of(bytes, size) == 8 ? 72 : 80));
    return save_count++;
}

/* The record's name, as the devices print it. */
static const char* save_name(int i) {
    static char out[4][64];
    static int  next;
    char*       s = out[next++ % 4];
    int64_t     serial = word_at(saves[i].stamp + 16);
    snprintf(
        s,
        64,
        "%s%lld.%lld.%lld",
        serial >> 62 & 1 ? "c" : "",
        (long long)word_at(saves[i].stamp),
        (long long)word_at(saves[i].stamp + 8),
        (long long)(serial & 0xFFFFFFFF));
    return s;
}

static int save_named(const char* word, size_t n) {
    for (int i = 0; i < save_count; i++) {
        const char* s = save_name(i);
        if (strlen(s) == n && !memcmp(s, word, n))
            return i;
    }
    return -1;
}

/* ---- devices ---- */

struct revision {
    uint32_t len;
    uint8_t  bytes[80];
};

/* What the explorer knows of a device, beside the store itself. */
struct replica {
    struct device* d;
    pid_t          pid;
    int            asked, answered;
    int            boots, number;
    uint32_t       scanned; /* commits whose records are in have and journal */
    struct set     have;
    uint32_t       journal[SAVES_MAX]; /* the commit of record i of have */
    char*          shown;              /* the last answer to show */
    struct set     lost;               /* what the last power cut took */
    struct set     whole;              /* late saves that it could open, with all they follow */
    struct lack {                      /* records that came without contents, given up elsewhere */
        int     save;
        uint8_t digest[32];
    } lack[LACKS_MAX];
    int        lacks;
    struct set unsent;  /* saves whose contents the last sender could not give */
    bool       blocked; /* it had no room for a record of the last sender */
    uint32_t   cut, keep, refuse, refusal;
    int        added; /* CUT or REFUSE if explore_stops put that in, else -1 */
    int64_t    room;  /* the files and folders that its open views can still get */
    int64_t    left;  /* the changes of files that its journal can still get */
};
static struct replica replica[DEVICES + 1];

/* What the devices say that a journal holds, one branch, and all open views of a
 * project together, each with its root (sys.fs.GENERATIONS, sys.fs.tree.FILES and
 * POOL). */
static int journal_most, files_most, shared_most;

static struct revision registers[REGISTERS];
static struct set      contained[REGISTERS]; /* every save in each */

struct branch {
    int64_t    id;
    struct set covers; /* every save that some device showed on it */
    bool       closed;
    struct set let_go; /* every save that a closer saw on it when it closed it */
    struct set closes; /* the closes */
};
static struct branch branches[BRANCHES];
static int           branch_count;

/* The one text that every device must show for a revision, for good. */
static struct fact {
    char* revision;
    char* text;
} facts[FACTS_MAX];
static int fact_count;

static void* memory(size_t n) {
    void* p = malloc(n);
    if (!p)
        abort();
    return p;
}

static char* text_copy(const char* s, size_t n) {
    char* p = memory(n + 1);
    memcpy(p, s, n);
    p[n] = 0;
    return p;
}

static void scan(struct replica* r) {
    struct disk* disk = &r->d->disk;
    for (; r->scanned < disk->count; r->scanned++) {
        const struct commit* c = &disk->commit[r->scanned];
        if (c->size < 72 || memcmp(disk->arena + c->at, "GRDNFIL", 7))
            continue;
        int i = save_known(disk->arena + c->at, c->size);
        set_add(&r->have, i);
        r->journal[i] = r->scanned;
    }
}

static void halt(struct replica* r) {
    if (r->pid <= 0)
        return;
    close(r->asked);
    close(r->answered);
    kill(r->pid, SIGKILL); /* it waits for a command, so it writes nothing more */
    r->pid = 0;
}

/* The device's end after its answer pipe closed: true for a planned cut. */
static bool ended(struct replica* r) {
    int status = 0;
    close(r->asked);
    close(r->answered);
    waitpid(r->pid, &status, 0);
    r->pid = 0;
    if (WIFEXITED(status) && WEXITSTATUS(status) == EXIT_CUT)
        return true;
    uint32_t n = r->d->answer_size < 2000 ? r->d->answer_size : 2000;
    fail(
        "fault: device %d ended with status %x: %.*s",
        (int)(r - replica),
        status,
        (int)n,
        r->d->answer + r->d->answer_size - n);
}

static bool answered(struct replica* r) {
    char byte;
    if (read(r->answered, &byte, 1) != 1)
        return false;
    r->d->answer[r->d->answer_size] = 0;
    return true;
}

static int by_word(const void* a, const void* b) {
    return strcmp(*(char* const*)a, *(char* const*)b);
}

/* A device lists the saves of a revision in the order they came to it. */
static void sort_covers(char* text) {
    for (char* at = text; (at = strstr(at, "\ncovers ")) != NULL;) {
        char* words[SAVES_MAX];
        char  line[SAVES_MAX * 24];
        int   n = 0;
        char* end = strchr(at += 8, '\n');
        if ((size_t)(end - at) >= sizeof line)
            fail("limit: too many saves in a revision");
        memcpy(line, at, (size_t)(end - at));
        line[end - at] = 0;
        char* next = NULL;
        for (char* w = strtok_r(line, " ", &next); w; w = strtok_r(NULL, " ", &next))
            words[n++] = w;
        qsort(words, (size_t)n, sizeof words[0], by_word);
        for (int i = 0; i < n; i++) {
            size_t size = strlen(words[i]);
            memcpy(at, words[i], size);
            at += size;
            *at++ = i + 1 < n ? ' ' : '\n';
        }
    }
}

static uint64_t digest; /* of this scenario's answers, in order */

/* One command. False when the power went before its answer. */
static bool ask(struct replica* r, struct command c) {
    r->d->command = c;
    char byte = 0;
    if (write(r->asked, &byte, 1) != 1)
        fail("fault: device %d is gone", (int)(r - replica));
    if (!answered(r))
        return !ended(r);
    char* said = r->d->answer; /* what the service says on its console comes first */
    while (!strncmp(said, "fspeer: ", 8))
        said = strchr(said, '\n') + 1;
    r->d->answer_size -= (uint32_t)(said - r->d->answer);
    memmove(r->d->answer, said, r->d->answer_size + 1);
    sort_covers(r->d->answer);
    uint8_t sum[32];
    sha256(r->d->answer, strlen(r->d->answer), sum);
    digest = (digest ^ (uint64_t)word_at(sum)) * UINT64_C(0x100000001B3);
    return true;
}

static int status_of(const struct replica* r) {
    int v = -1;
    sscanf(r->d->answer, "%d", &v);
    return v;
}
static int64_t file_of(const struct replica* r) {
    int       v = 0;
    long long f = 0;
    sscanf(r->d->answer, "%d %lld", &v, &f);
    return f;
}

#define BOOT_IDS     100
#define DEVICE_BOOTS 40
static int64_t first_id(int64_t author, int64_t boot) {
    return 2 + BOOT_IDS * ((author - 1) * DEVICE_BOOTS + boot - 1);
}

static bool boot(struct replica* r) {
    int asked[2], answers[2], n = (int)(r - replica);
    if (++r->boots > DEVICE_BOOTS)
        fail("limit: too many boots");
    if (pipe(asked) || pipe(answers))
        fail("limit: no pipes: %s", strerror(errno));
    r->d->answer_size = 0;
    for (int i = 0; i <= OTHER; i++) /* halted ones; a live one stays */
        waitpid(-1, NULL, WNOHANG);
    r->pid = fork();
    if (r->pid < 0)
        fail("limit: no process: %s", strerror(errno));
    if (r->pid == 0) {
        close(asked[1]);
        close(answers[0]);
        for (int i = 0; i <= OTHER; i++)
            if (replica[i].pid > 0 && i != n)
                close(replica[i].asked), close(replica[i].answered);
        device_run(r->d, asked[0], answers[1]);
    }
    close(asked[0]);
    close(answers[1]);
    r->asked = asked[1];
    r->answered = answers[0];
    if (!answered(r))
        return !ended(r);
    struct command c = {
        .op = 0,
        .a = n,
        .b = first_id(n == OTHER ? 1 : n + 1, r->boots),
        .c = plain && n != OTHER ? 0 : 2,
        .number = r->boots
    }; /* the other project has files with the same IDs */
    if (!ask(r, c))
        return false;
    int records;
    if (status_of(r) != 0
        || sscanf(r->d->answer, "0 %d %d %d %d", &records, &journal_most, &files_most, &shared_most)
               != 4)
        fail("mount: device %d: status %d", n, status_of(r));
    return true;
}

/* ---- what a device shows ---- */

/* The part of an answer about one branch, or the catalogue for 0: its bytes
 * after the heading, or NULL. */
static const char* section(const char* text, int64_t id, size_t* n) {
    char        heading[32];
    int         h = id ? snprintf(heading, sizeof heading, "\n@%lld\n", (long long)id)
                       : snprintf(heading, sizeof heading, "\n@catalogue\n");
    const char* at = text ? strstr(text, heading) : NULL;
    if (!at)
        return NULL;
    at += h;
    const char* end = strstr(at - 1, "\n@");
    *n = end ? (size_t)(end + 1 - at) : strlen(at);
    return at;
}

/* The next branch in the text after id, or 0. */
static int64_t next_branch(const char* text, int64_t id) {
    int64_t best = 0;
    for (const char* at = text; at && (at = strstr(at, "\n@")); at += 2) {
        long long v = 0;
        if (sscanf(at, "\n@%lld\n", &v) == 1 && v > id && (!best || v < best))
            best = v;
    }
    return best;
}

/* The words of the section's covers line. */
static struct set covers_of(const char* s, size_t n) {
    struct set  covers = { 0 };
    const char* at = s ? memmem(s, n, "covers", 6) : NULL;
    if (!at)
        return covers;
    for (at += 6; *at == ' ';) {
        const char* word = ++at;
        while (*at != ' ' && *at != '\n')
            at++;
        int i = save_named(word, (size_t)(at - word));
        if (i < 0)
            fail("covers: a save that no store has: %.*s", (int)(at - word), word);
        set_add(&covers, i);
    }
    return covers;
}

/* The revision that a section starts with. False if it says a status. */
static bool revision_of(const char* s, size_t n, struct revision* out) {
    *out = (struct revision){ 0 };
    if (n < 11 || memcmp(s, "revision 0 ", 11))
        return false;
    for (const char* at = s + 11; at[0] != '\n' && at[0] != '-'; at += 2) {
        unsigned v;
        if (sscanf(at, "%2x", &v) != 1 || out->len == sizeof out->bytes)
            fail("answer: no revision in %.60s", s);
        out->bytes[out->len++] = (uint8_t)v;
    }
    return true;
}

/* A line of a listing: parent/name#id, then a revision, contents, their
 * alternatives and a kind. */
struct entry {
    int64_t     parent, id;
    const char* name;
    size_t      name_size;  /* without what tells two of one name apart */
    size_t      label_size; /* with it */
    const char* rest;       /* from the revision on */
    size_t      rest_size;
    const char* body; /* after the revision */
    size_t      body_size;
    size_t      value_size; /* of the body, without alternatives and kind */
    const char* kind;       /* the kind, or the end */
    size_t      kind_size;
};

static bool entry_next(const char** at, const char* end, struct entry* e) {
    while (*at && *at < end) {
        const char* line = *at;
        const char* stop = memchr(line, '\n', (size_t)(end - line));
        stop = stop ? stop : end;
        *at = stop < end ? stop + 1 : end;
        const char* slash = memchr(line, '/', (size_t)(stop - line));
        const char* hash = memchr(line, '#', (size_t)(stop - line));
        if (line[0] != ' ' || line[1] < '0' || line[1] > '9' || !slash || !hash || hash < slash)
            continue;
        const char* rest = memchr(hash, ' ', (size_t)(stop - hash));
        const char* twin = memmem(slash, (size_t)(hash - slash), " [", 2);
        if (!rest)
            continue;
        const char* body = memchr(rest + 1, ' ', (size_t)(stop - rest - 1));
        body = body ? body : stop;
        const char* heads = memmem(body, (size_t)(stop - body), " <", 2);
        const char* kind = memmem(body, (size_t)(stop - body), " kind ", 6);
        kind = kind ? kind : stop;
        heads = heads && heads < kind ? heads : kind;
        *e = (struct entry){
            .parent = atoll(line + 1),
            .id = atoll(hash + 1),
            .name = slash + 1,
            .name_size = (size_t)((twin ? twin : hash) - slash - 1),
            .label_size = (size_t)(hash - slash - 1),
            .rest = rest,
            .rest_size = (size_t)(stop - rest),
            .body = body,
            .body_size = (size_t)(stop - body),
            .value_size = (size_t)(heads - body),
            .kind = kind,
            .kind_size = (size_t)(stop - kind)
        };
        return true;
    }
    return false;
}

static bool entry_of(const char* s, size_t n, int64_t id, struct entry* e) {
    for (const char* at = s; entry_next(&at, s + n, e);)
        if (e->id == id)
            return true;
    return false;
}

/* The file at a path from a folder, or 0. */
static int64_t file_from(const char* s, size_t n, int64_t parent, const char* path) {
    while (s && parent) {
        size_t       size = strcspn(path, "/");
        struct entry e;
        int64_t      found = 0;
        for (const char* at = s; !found && entry_next(&at, s + n, &e);)
            if (e.parent == parent && e.name[size] == '#' && e.name_size == size
                && !memcmp(e.name, path, size))
                found = e.id;
        if (!path[size] || !found)
            return found;
        parent = found;
        path += size + 1;
    }
    return 0;
}

static int64_t file_at(const char* s, size_t n, const char* path) {
    return file_from(s, n, 1, path);
}

/* The path of a file from a folder that has it: /name/name, or nothing for the
 * folder itself. It is without the marks of names that others share. */
static bool path_in(const char* s, size_t n, int64_t id, int64_t folder, char out[128]) {
    char         longer[128];
    struct entry e;
    out[0] = 0;
    for (int depth = 0; id != folder; depth++, id = e.parent) {
        if (depth == 16 || !entry_of(s, n, id, &e))
            return false;
        snprintf(longer, sizeof longer, "/%.*s%s", (int)e.name_size, e.name, out);
        memcpy(out, longer, sizeof longer);
    }
    return true;
}

/* Is the file in this folder, at any depth, or the folder itself? */
static bool under(const char* s, size_t n, int64_t id, int64_t folder) {
    char path[128];
    return path_in(s, n, id, folder, path);
}

static bool same_bytes(const char* a, size_t n, const char* b, size_t m) {
    return n == m && !memcmp(a, b, n);
}
/* Of two that share a name one is shown under another, with a revision that
 * says so. Both go once it has the name alone. */
static bool same_state(const struct entry* a, const struct entry* b) {
    return same_bytes(a->name, a->label_size, b->name, b->label_size)
             ? same_bytes(a->rest, a->rest_size, b->rest, b->rest_size)
             : same_bytes(a->body, a->body_size, b->body, b->body_size);
}
#define NAME_ROOM 300 /* for 255 bytes, a few of which print as three */

/* A name without what tells two of one name apart, which comes before the .txt
 * of a.txt. */
static void plain_name(const struct entry* e, char out[NAME_ROOM]) {
    const char *end = e->name + e->label_size, *rest = end;
    if (e->name_size < e->label_size)
        while (rest[-1] != ']')
            rest--;
    snprintf(out, NAME_ROOM, "%.*s%.*s", (int)e->name_size, e->name, (int)(end - rest), rest);
}

static bool same_place(const struct entry* a, const struct entry* b) {
    char x[NAME_ROOM], y[NAME_ROOM];
    plain_name(a, x);
    plain_name(b, y);
    return a->parent == b->parent && !strcmp(x, y);
}

/* The next closed branch with late saves in a text, after id. */
static int64_t next_late(const char* text, int64_t id, struct revision* out, struct set* covers) {
    for (const char* at = text; (at = strstr(at, "\n@late ")); at++) {
        int64_t file = atoll(at + 7);
        if (file <= id)
            continue;
        const char* s = strchr(at + 1, '\n') + 1;
        const char* end = strstr(s, "\n@");
        size_t      n = end ? (size_t)(end + 1 - s) : strlen(s);
        if (!revision_of(s, n, out))
            fail("answer: late work: %.*s", (int)n, s);
        *covers = covers_of(s, n);
        return file;
    }
    return 0;
}

static struct branch* branch_of(int64_t id) {
    for (int i = 0; i < branch_count; i++)
        if (branches[i].id == id)
            return &branches[i];
    if (branch_count == BRANCHES)
        fail("limit: too many branches");
    branches[branch_count] = (struct branch){ .id = id };
    return &branches[branch_count++];
}

/* The records here that came without contents which have not come since. */
static struct set without(const struct replica* r) {
    const struct disk* disk = &r->d->disk;
    struct set         out = { 0 };
    for (int i = 0; i < r->lacks; i++) {
        uint32_t at = disk->count;
        while (at && memcmp(disk->commit[at - 1].key, r->lack[i].digest, 32))
            at--;
        if (set_has(&r->have, r->lack[i].save) && (!at || !disk->commit[at - 1].size))
            set_add(&out, r->lack[i].save);
    }
    return out;
}

static bool gave_up(const struct replica* r) {
    struct set some = without(r);
    if (set_meets(&some, &some))
        return true;
    for (uint32_t i = 0; i < r->d->disk.count; i++)
        if (!r->d->disk.commit[i].size)
            return true;
    return false;
}

/* Does this file show that its contents were given up? */
static bool forgone(const char* s, size_t n, int64_t file) {
    struct entry e;
    return file && entry_of(s, n, file, &e) && memmem(e.rest, e.rest_size, " unread 10", 10);
}

/* Were the contents of any file given up? If it is a folder, what is in it is
 * not listed. */
static bool forgoes(const char* s, size_t n) {
    return memmem(s, n, " unread 10", 10);
}

/* Is this path in a folder whose own contents were given up? What is there
 * can't be listed, and yet be worked on. */
static bool unlisted(const char* s, size_t n, const char* path) {
    char folder[64];
    snprintf(folder, sizeof folder, "%s", path);
    for (char* last; (last = strrchr(folder, '/'));) {
        *last = 0;
        if (forgone(s, n, file_at(s, n, folder)))
            return true;
    }
    return false;
}

/* Is all that a shows in b too? Only contents that one of them gave up may
 * differ, and what is in a folder whose own contents b gave up, as b cannot
 * list that. */
static bool shown_in(const char* a, size_t n, const char* b, size_t m) {
    for (size_t i = 0, k; i < n; i += k) {
        const char* line = a + i;
        const char* at = line;
        const char* end = memchr(line, '\n', n - i);
        k = end ? (size_t)(end + 1 - line) : n - i;
        struct entry e, f;
        if (entry_next(&at, line + k, &e)) {
            if (!entry_of(b, m, e.id, &f)) {
                if (!entry_of(a, n, e.parent, &f)
                    || (entry_of(b, m, e.parent, &f) && !forgone(b, m, e.parent)))
                    return false;
                continue;
            }
            const char *x = e.body + e.value_size, *y = f.body + f.value_size;
            if (!same_place(&e, &f)
                || !same_bytes(e.rest, e.rest_size - e.body_size, f.rest, f.rest_size - f.body_size)
                || !same_bytes(x, e.body_size - e.value_size, y, f.body_size - f.value_size)
                || (!forgone(a, n, e.id) && !forgone(b, m, e.id)
                    && !same_bytes(e.body, e.value_size, f.body, f.value_size)))
                return false;
        } else if (k < 6 || memcmp(line, " list ", 6)) {
            at = b;
            while ((at = memmem(at, (size_t)(b + m - at), line, k)) && at != b && at[-1] != '\n')
                at++;
            if (!at)
                return false;
        }
    }
    return true;
}

/* Two texts of one branch or revision that say the same, apart from what a
 * device that gave up contents cannot show. */
static bool same_text(const char* a, size_t n, const char* b, size_t m) {
    if (n == m && !memcmp(a, b, n))
        return true;
    if (!memmem(a, n, " unread 10", 10) && !memmem(b, m, " unread 10", 10))
        return false;
    return shown_in(a, n, b, m) && shown_in(b, m, a, n);
}

/* A revision holds one state of the files for good, on every device and
 * after every restart and collection. A file whose body the device gave up
 * while nothing named it opens Unavailable when another device's record
 * names it again. One that the device showed before must stay readable. */
static void check_contents(
    const struct replica* r,
    const char*           s,
    size_t                n,
    const char*           old,
    size_t                old_size,
    const char*           where) {
    bool wrong = memmem(s, n, " next ", 6) != NULL;
    for (const char* line = s; line < s + n;) {
        size_t      size = strcspn(line, "\n") + 1;
        const char* unread = memmem(line, size, " unread ", 8);
        if (!memcmp(line, " list ", 6))
            wrong |= memcmp(line, " list 10\n", 9) != 0;
        if (unread) {
            char had[128];
            snprintf(had, sizeof had, "%.*s v", (int)(unread - line), line);
            wrong |= memcmp(unread, " unread 10", 10) || !gave_up(r)
                  || (old && memmem(old, old_size, had, strlen(had)));
        }
        line += size;
    }
    if (wrong)
        fail("unreadable: device %d, %s:\n%.*s", (int)(r - replica), where, (int)n, s);
    struct revision revision;
    if (!revision_of(s, n, &revision))
        return;
    const char* line = memchr(s, '\n', n);
    size_t      head = (size_t)(line + 1 - s);
    for (int i = 0; i < fact_count; i++) {
        if (strlen(facts[i].revision) != head || memcmp(facts[i].revision, s, head))
            continue;
        if (!same_text(facts[i].text, strlen(facts[i].text), s + head, n - head))
            fail(
                "changed revision: device %d, %s: %.*sshowed before:\n%sand now:\n%.*s",
                (int)(r - replica),
                where,
                (int)head,
                s,
                facts[i].text,
                (int)(n - head),
                s + head);
        return;
    }
    if (memmem(s, n, " unread 10", 10))
        return;
    if (fact_count == FACTS_MAX)
        fail("limit: too many revisions");
    facts[fact_count++] = (struct fact){ text_copy(s, head), text_copy(s + head, n - head) };
}

/* ---- held sessions ---- */

static char*   held[DEVICES][SLOTS];   /* what an open session showed last */
static bool    pinned[DEVICES][SLOTS]; /* it is of one revision, not of a branch */
static int64_t held_branch[DEVICES][SLOTS];

/* A file open for writing in one, as the branch showed it then. */
static struct edit {
    bool       open, create;
    bool       changed;      /* by this device, so it can't be saved over */
    int64_t    file, parent; /* 0 is a new one, which goes into this folder */
    char       name[32];     /* and gets this name, or path, there */
    char       was[1024];    /* its alternatives and its kind */
    char       revision[80];
    struct set had; /* the records that the device had */
} edits[DEVICES][SLOTS];

/* A copy from the other project on its way to one. It goes where that was free,
 * or over the file that was there, and not if that changed meanwhile. */
static struct arrival {
    bool    open;
    bool    moved; /* what is at the place in that folder has been another */
    bool    away;  /* so may it have been, out of sight */
    bool    blind; /* what was there when it was asked for couldn't be listed */
    int32_t path;
    int64_t parent, onto, number;
    uint8_t token[24];
} arrivals[DEVICES][SLOTS];

static char* elsewhere; /* what the other project shows */

static void let_go(struct replica* r) {
    for (int i = 0; i < SLOTS; i++) {
        free(held[r - replica][i]);
        held[r - replica][i] = NULL;
        edits[r - replica][i].open = arrivals[r - replica][i].open = false;
    }
}

static int64_t rows_of(const char* s, size_t n) {
    int64_t      rows = 1; /* the root */
    struct entry e;
    for (const char* at = s; at && entry_next(&at, s + n, &e);)
        rows++;
    return rows;
}

static int64_t births(const struct set* s, int i);

/* The files and folders of a branch or revision, at most. A folder that gave its
 * contents up doesn't list what is in it. */
static int64_t rows_most(const struct replica* r, const char* s, size_t n) {
    return s && memmem(s, n, " list 10", 8) ? 1 + births(&r->have, -1) : rows_of(s, n);
}

/* The files and folders of a revision that some device showed, or NULL. */
static const char* text_of(const struct revision* v) {
    struct revision one;
    for (int i = 0; i < fact_count; i++)
        if (revision_of(facts[i].revision, strlen(facts[i].revision), &one) && one.len == v->len
            && !memcmp(one.bytes, v->bytes, v->len))
            return facts[i].text;
    return NULL;
}

/* A filesystem without branches is open itself. */
static bool in_session(int n, int64_t branch) {
    if (plain)
        return true;
    for (int i = 0; i < SLOTS; i++)
        if (held[n][i] && !pinned[n][i] && held_branch[n][i] == branch)
            return true;
    return false;
}

/* What doesn't fit beside the open sessions opens once they are closed. */
static bool close_sessions(struct replica* r) {
    let_go(r);
    for (int i = 0; i < SLOTS; i++)
        if (!ask(r, (struct command){ .op = 15, .a = i }))
            return false;
    return true;
}

/* Ask for everything and check what must hold of any one answer. */
static bool show(struct replica* r) {
    if (!ask(r, (struct command){ .op = 19 }))
        return false;
    int       n = (int)(r - replica), status = -1, records = -1;
    long long room = -1, left = -1;
    if (strstr(r->d->answer, "\nview 4\n") && (held[n][0] || held[n][1])) {
        char*   first = text_copy(r->d->answer, strlen(r->d->answer));
        bool    in[2 * BRANCHES] = { 0 };
        int64_t id = 0;
        for (int i = 0; i < 2 * BRANCHES && (id = next_branch(first, id)) != 0; i++)
            in[i] = in_session(n, id);
        if (!close_sessions(r) || !ask(r, (struct command){ .op = 19 }))
            return false;
        sscanf(first, "%*d %*d %lld", &room);
        for (int i = id = 0; i < 2 * BRANCHES && (id = next_branch(first, id)) != 0; i++) {
            size_t      size = 0;
            const char* s = section(first, id, &size);
            if (size < 7 || memcmp(s, "view 4\n", 7))
                continue;
            s = section(r->d->answer, id, &size);
            if (in[i] || rows_most(r, s, size) <= room)
                fail(
                    "wrong answer: device %d had room for %lld files and did not open branch %lld",
                    n,
                    room,
                    (long long)id);
        }
        free(first);
    }
    sscanf(r->d->answer, "%d %d %lld %lld", &status, &records, &room, &left);
    r->room = room;
    r->left = left;
    if (room < 0 || left < 0)
        fail("no room: device %d has room for %lld files and %lld changes", n, room, left);
    /* Without branches the files are always open, and a deleted one keeps its place. */
    if (plain ? room != files_most - 1 - births(&r->have, -1)
              : !held[n][0] && !held[n][1] && room != shared_most)
        fail("leaked: device %d has no open session and room for %lld files", n, room);
    if (status == 7)
        fail(
            "projection: device %d shows rows that a fresh projection does not:\n%s",
            n,
            r->d->answer);
    if (status != 0)
        fail("answer: device %d cannot show: %.200s", n, r->d->answer);
    int held = 0;
    for (int i = 0; i < save_count; i++)
        held += set_has(&r->have, i);
    if (records > journal_most)
        fail("journal: device %d counts %d records", n, records);
    if (records != held)
        fail("journal: device %d counts %d records and its store has %d", n, records, held);
    char*  before = r->shown;
    char*  now = text_copy(r->d->answer, r->d->answer_size);
    size_t size, old_size;
    r->shown = now;
    const char* s = section(now, 0, &size);
    if (!s)
        fail("answer: no catalogue: %.200s", now);
    for (int64_t id = 0; (id = next_branch(now, id)) != 0;) {
        s = section(now, id, &size);
        char where[32];
        snprintf(where, sizeof where, "branch %lld", (long long)id);
        if (size >= 5 && !memcmp(s, "view ", 5))
            fail("unreadable: device %d, %s does not open: %.*s", n, where, (int)size, s);
        struct branch* b = branch_of(id);
        const char*    old = section(before, id, &old_size);
        if (id == INT64_MAX && memmem(s, size, " unread ", 8))
            fail("unreadable: device %d, Main never closes:\n%.*s", n, (int)size, s);
        check_contents(r, s, size, old, old_size, where);
        struct set covers = covers_of(s, size);
        for (int i = 0; i < SETS; i++)
            if (r->have.bits[i] & b->closes.bits[i])
                fail(
                    "not closed: device %d has a close of branch %lld and shows it:\n%.*s",
                    n,
                    (long long)id,
                    (int)size,
                    s);
        bool undone = false; /* the power took what gave the branch its saves */
        for (int i = 0; i < save_count; i++)
            undone |= set_has(&r->lost, i) && !saves[i].branch && saves[i].file == id;
        if (old && !undone) {
            struct set      prior = covers_of(old, old_size), kept = covers;
            struct revision unused;
            set_join(&kept, &b->let_go);
            set_join(&kept, &r->lost);
            if (revision_of(s, size, &unused) && !set_within(&prior, &kept))
                fail(
                    "lost save: device %d, branch %lld no longer has a save that it had:\n%.*sand "
                    "now:\n%.*s",
                    n,
                    (long long)id,
                    (int)old_size,
                    old,
                    (int)size,
                    s);
        }
        set_join(&b->covers, &covers);
    }
    free(before);
    return true;
}

/* Only the branches that the new records are about may look different, and
 * with no new record nothing may. */
static void check_rest(
    const struct replica* r, const char* before, const struct set* had, const char* what) {
    int  n = (int)(r - replica), fresh = 0;
    bool about[BRANCHES + 1] = { false };
    for (int i = 0; i < save_count; i++) {
        if ((!set_has(&r->have, i) || set_has(had, i)) && !set_has(&r->lost, i))
            continue;
        fresh++;
        about[branch_of(saves[i].branch ? saves[i].branch : saves[i].file) - branches] = true;
    }
    size_t      a = 0, b = 0;
    const char* old = section(before, 0, &a);
    const char* now = section(r->shown, 0, &b);
    if (!fresh && !same_text(old, a, now, b))
        fail(
            "changed without a record: device %d, %s: the catalogue was\n%.*sand is\n%.*s",
            n,
            what,
            (int)a,
            old,
            (int)b,
            now);
    struct entry e, f;
    for (int back = 0; back < 2; back++) /* what was there, then what is */
        for (const char* at = back ? now : old; entry_next(&at, back ? now + b : old + a, &e);) {
            if (about[branch_of(e.id) - branches])
                continue;
            if (!entry_of(back ? old : now, back ? a : b, e.id, &f) || !same_place(&e, &f)
                || !same_state(&e, &f))
                fail(
                    "another entry changed: device %d, %s: branch %lld in\n%.*sand in\n%.*s",
                    n,
                    what,
                    (long long)e.id,
                    (int)a,
                    old,
                    (int)b,
                    now);
        }
    for (int i = 0; i < branch_count; i++) {
        a = b = 0;
        old = section(before, branches[i].id, &a);
        now = section(r->shown, branches[i].id, &b);
        if (about[i] || (!old && !now))
            continue;
        if (!old || !now || !same_text(old, a, now, b))
            fail(
                "another branch changed: device %d, %s: branch %lld was\n%.*sand is\n%.*s",
                n,
                what,
                (long long)branches[i].id,
                (int)a,
                old ? old : "",
                (int)b,
                now ? now : "");
    }
}

static void digest_of(const struct revision* v, uint8_t out[32]);

/* The device opens this save with all that it follows. The answer is 4 if
 * other open sessions leave no room for it. */
static bool look_at(struct replica* r, int save) {
    struct revision one = { .len = 32 };
    memcpy(one.bytes, "GRDNREV2", 8);
    memcpy(one.bytes + 8, saves[save].stamp, 24);
    struct command c = { .op = 21, .len = 32 };
    digest_of(&one, c.data);
    if (!ask(r, c))
        fail("fault: a look met a planned cut");
    return r->d->answer[0] == 'r' && !memmem(r->d->answer, r->d->answer_size, " unread ", 8);
}

/* Can it? If there is no room, its sessions close. */
static bool opens(struct replica* r, int save) {
    const int64_t room = r->room;
    bool          can = look_at(r, save);
    if (status_of(r) == 4 && room < shared_most) {
        if (!close_sessions(r) || !show(r))
            fail("fault: a look met a planned cut");
        can = look_at(r, save);
    }
    if (r->room != room && r->d->answer[0] == 'r'
        && rows_most(r, r->d->answer, r->d->answer_size) <= room)
        fail(
            "wrong answer: device %d had room for %lld files and did not open %s",
            (int)(r - replica),
            (long long)room,
            save_name(save));
    return can;
}

/* Two devices offer the same late saves of a branch, unless one can't open
 * a save that the other offers. */
static bool same_late(struct replica* r, struct replica* o, int64_t after) {
    struct replica* by[2] = { r, o };
    struct revision late[2];
    struct set      covers;
    if (next_late(r->shown, after, &late[0], &covers)
        != next_late(o->shown, after, &late[1], &covers))
        return false;
    if (late[0].len == late[1].len && !memcmp(late[0].bytes, late[1].bytes, late[0].len))
        return true;
    for (int i = 0; i < 2; i++)
        for (uint32_t at = 8; at < late[i].len; at += 24)
            if (!look_at(by[1 - i], save_find(late[i].bytes + at)))
                return true;
    return false;
}

/* The same for all that two devices show, a branch at a time. */
static bool same_shown(struct replica* r, struct replica* o) {
    const char *a = strchr(r->shown, '\n'), *b = strchr(o->shown, '\n');
    int64_t     after = 0;
    while (a && b) {
        const char *x = strstr(a + 1, "\n@"), *y = strstr(b + 1, "\n@");
        if (!strncmp(a, "\n@late ", 7) && !strncmp(b, "\n@late ", 7)) {
            if (atoll(a + 7) != atoll(b + 7) || !same_late(r, o, after))
                return false;
            after = atoll(a + 7);
        } else if (!same_text(
                       a, x ? (size_t)(x - a) : strlen(a), b, y ? (size_t)(y - b) : strlen(b)))
            return false;
        a = x;
        b = y;
    }
    return !a && !b;
}

/* Devices that hold the same records show the same. */
static void check_same(struct replica* r) {
    for (int i = 0; i < DEVICES; i++) {
        struct replica* o = &replica[i];
        if (o == r || !o->shown || !set_equal(&o->have, &r->have))
            continue;
        if (!same_shown(r, o))
            fail(
                "diverged: devices %d and %d hold the same records and show\n%sand\n%s",
                (int)(r - replica),
                i,
                r->shown,
                o->shown);
    }
}

/* Can the file, or the folder of a new one, have changed and changed back?
 * Mostly its revision tells. One record that moves the file gives it a new
 * revision too, and changes nothing that is saved over. And it has its old
 * revision again once somebody deleted what they had saved beside it, or saved
 * in a folder that was gone. That takes two records, and one of them is about it
 * or what is in it. */
static bool revised(
    const struct replica* r, const struct edit* e, const char* s, size_t n, int64_t branch) {
    struct entry f;
    int64_t      file = e->file ? e->file : e->parent;
    if (file == 1 || !entry_of(s, n, file, &f))
        return false;
    bool same =
        !e->file || same_bytes(f.rest, f.rest_size - f.body_size, e->revision, strlen(e->revision));
    if (!same && f.parent == e->parent && same_bytes(f.name, f.name_size, e->name, strlen(e->name)))
        return true;
    int  fresh = 0;
    bool about = !same;
    for (int i = 0; i < save_count; i++) {
        if (!set_has(&r->have, i) || set_has(&e->had, i))
            continue;
        if (saves[i].branch == branch) {
            fresh++;
            about |= under(s, n, saves[i].file, file);
        } else if (!saves[i].branch && saves[i].file == branch) {
            /* A publication brings any number of saves, all at once. */
            fresh += same ? 1 : 2;
            about = true;
        }
    }
    return about && fresh > 1;
}

/* Has the file other contents or another kind than it had before? */
static bool differs(const struct replica* r, const char* before, int64_t branch, int64_t file) {
    size_t       n = 0, m = 0;
    const char * old = section(before, branch, &n), *now = section(r->shown, branch, &m);
    struct entry e, f;
    return old && now && entry_of(old, n, file, &e) && entry_of(now, m, file, &f)
        && !same_bytes(
               e.body + e.value_size,
               e.body_size - e.value_size,
               f.body + f.value_size,
               f.body_size - f.value_size);
}

/* The path that the file has by now, without the marks of shared names. */
static bool edit_path(const struct edit* e, const char* s, size_t n, char out[128]) {
    char folder[128];
    if (e->file)
        return path_in(s, n, e->file, 1, out);
    if (!path_in(s, n, e->parent, 1, folder))
        return false;
    snprintf(out, 128, "%s/%.31s", folder, e->name);
    return true;
}

static void edit_opened(struct edit* e, const char* s, size_t n, const char* path, bool create) {
    *e = (struct edit){ .open = true, .create = create, .file = file_at(s, n, path), .parent = 1 };
    struct entry f;
    if (e->file && entry_of(s, n, e->file, &f)) {
        snprintf(
            e->was,
            sizeof e->was,
            "%.*s",
            (int)(f.body_size - f.value_size),
            f.body + f.value_size);
        snprintf(e->revision, sizeof e->revision, "%.*s", (int)(f.rest_size - f.body_size), f.rest);
    }
    /* The folders on the way that are there already keep their identity. */
    char way[32];
    for (const char* at = path; (at = strchr(at, '/')) != NULL; at++) {
        snprintf(way, sizeof way, "%.*s", (int)(at - path), path);
        int64_t folder = file_at(s, n, way);
        if (!folder)
            break;
        e->parent = folder;
        snprintf(e->name, sizeof e->name, "%s", at + 1);
    }
    if (e->parent == 1)
        snprintf(e->name, sizeof e->name, "%s", path);
}

static void check_held(struct replica* r) {
    int n = (int)(r - replica);
    for (int i = 0; i < SLOTS; i++) {
        if (!held[n][i])
            continue;
        if (!ask(r, (struct command){ .op = 14, .a = i }))
            fail("fault: a look met a planned cut");
        char where[32];
        snprintf(where, sizeof where, "slot s%d", i);
        struct revision unused;
        bool            shows = revision_of(r->d->answer, r->d->answer_size, &unused);
        if (!shows && (pinned[n][i] || strncmp(r->d->answer, "revision 4 ", 11)))
            fail("closed view: device %d, slot s%d now answers\n%s", n, i, r->d->answer);
        if (shows)
            check_contents(
                r, r->d->answer, r->d->answer_size, held[n][i], strlen(held[n][i]), where);
        /* A branch moves on, a pin does not. The same revision reads as before,
         * except that contents which were given up can come back. */
        size_t line = strcspn(held[n][i], "\n");
        bool   same = shows && !strncmp(held[n][i], r->d->answer, line + 1);
        if (*held[n][i] && (same || pinned[n][i])
            && !same_text(held[n][i], strlen(held[n][i]), r->d->answer, r->d->answer_size))
            fail(
                "moved view: device %d, slot s%d showed\n%sand now\n%s",
                n,
                i,
                held[n][i],
                r->d->answer);
        free(held[n][i]);
        held[n][i] = text_copy(r->d->answer, r->d->answer_size);
    }
}

/* ---- power ---- */

#define LIAR 9 /* a writer that no device is */

/* The writer of a record is no device. Only an installed project passes such a
 * record on, since it takes any writer (sys.fs.peer.whole). */
static bool made_up(const uint8_t stamp[24]) {
    return word_at(stamp) < 1 || word_at(stamp) > DEVICES;
}

/* The files that a record on a device makes have IDs in a row. */
static int64_t made(const struct replica* r, int i, uint32_t* count) {
    const struct commit* c = &r->d->disk.commit[r->journal[i]];
    const uint8_t*       b = r->d->disk.arena + c->at;
    const uint32_t       form = form_of(b, c->size);
    uint32_t             deps, removed, name;
    *count = word_at(b + (form == 8 ? 80 : 88)) != 0;
    if (form == 8)
        return word_at(b + 72);
    memcpy(&deps, b + 128, 4);
    memcpy(&removed, b + 136, 4);
    memcpy(&name, b + 140, 4);
    if (*count)
        memcpy(count, b + 132, 4);
    return word_at(b + 144 + 24 * deps + 8 * removed + name + 8);
}

/* The files that these saves and save i made in branches. */
static int64_t births(const struct set* s, int i) {
    int64_t n = 0;
    for (int k = 0; k < save_count; k++) {
        if ((k != i && !set_has(s, k)) || !saves[k].branch)
            continue;
        int d = 0;
        while (d < DEVICES && !set_has(&replica[d].have, k))
            d++;
        uint32_t count = 0; /* of one that a power cut took, none */
        if (d < DEVICES)
            made(&replica[d], k, &count);
        n += count;
    }
    return n;
}

/* Has the device room for that record? A branch shows so many files at most, and
 * those that are open have to fit beside each other too. The
 * device has just shown what it has. */
static bool fits(const struct replica* r, const struct replica* from, int i) {
    /* Without branches a file that comes back still has its place. */
    if (plain)
        return set_size(&r->have) < journal_most && births(&none, i) <= r->room;
    const struct commit* c = &from->d->disk.commit[from->journal[i]];
    const uint8_t*       b = from->d->disk.arena + c->at;
    const bool           small = form_of(b, c->size) == 8;
    const int64_t        branch = saves[i].branch ? saves[i].branch : saves[i].file;
    size_t               n = 0;
    const char*          s = section(r->shown, branch, &n);
    const int64_t        now = rows_most(r, s, n), any = 1 + births(&r->have, i);
    struct entry         e;
    uint32_t             count, removed = 0;
    made(from, i, &count);
    if (!small)
        memcpy(&removed, b + 136, 4);
    int64_t changed = count + removed, most = now; /* the rows of the branch then */
    if (!small && word_at(b + 72) == 12)
        changed += now; /* a move can settle where the folders around it are */
    if (!saves[i].branch && small) {
        const uint32_t  at = 108 + 24 * (uint32_t)(b[104] | b[105] << 8) + b[106];
        struct revision v = { .len = b[107] };
        memcpy(v.bytes, b + at, v.len <= sizeof v.bytes ? v.len : 0);
        /* With saves on both sides a merge can bring back a folder that neither
         * shows. One with many saves to join doesn't say which it has. */
        const char*      text = text_of(&v);
        const size_t     size = text ? strlen(text) : 0;
        const struct set has = covers_of(s, n), gets = covers_of(text, size);
        const bool known = set_any(&has) && set_any(&gets) && !memmem(text, size, " list 10", 8);
        most = known && set_within(&has, &gets) ? rows_of(text, size)
             : known && set_within(&gets, &has)
                 ? now
                 : any;
    } else if (saves[i].branch) {
        /* Deleted folders come back with what is saved in them. */
        const int64_t parent = word_at(b + (small ? 80 : 88));
        const bool    back = (!births(&none, i) && !entry_of(s, n, saves[i].file, &e))
                          || (parent > 1 && !entry_of(s, n, parent, &e));
        most = back ? any : now + births(&none, i);
    }
    most = most < any ? most : any;
    return set_size(&r->have) < journal_most && r->left > changed && most <= files_most
        && (!in_session((int)(r - replica), branch) || most - rows_of(s, n) <= r->room);
}

/* Only its receiver ever had what a liar wrote. Without that it never was, and
 * neither was a branch that it made. */
static void forget(const struct replica* r, int i) {
    for (int d = 0; d < DEVICES; d++)
        if (set_has(&replica[d].have, i))
            return;
    uint32_t count;
    int64_t  id = made(r, i, &count);
    for (int b = 0; b < branch_count; b++) {
        branches[b].covers.bits[i / 64] &= ~(UINT64_C(1) << (i % 64));
        branches[b].closed |= !saves[i].branch && count && id == branches[b].id;
    }
}

/* The device's process is gone. Its store keeps the durable commits and,
 * by keep, some of those after them. A received record can go. */
static void lose_power(struct replica* r) {
    struct disk* disk = &r->d->disk;
    disk->count = disk->durable + r->keep % (disk->count - disk->durable + 1);
    disk->durable = disk->count;
    for (int i = 0; i < save_count; i++)
        if (set_has(&r->have, i) && r->journal[i] >= disk->count) {
            if (word_at(saves[i].stamp) == r - replica + 1
                && word_at(saves[i].stamp + 8) != r->boots)
                fail(
                    "lost save: device %d lost %s, which it had said was saved",
                    (int)(r - replica),
                    save_name(i));
            r->have.bits[i / 64] ^= UINT64_C(1) << (i % 64);
            set_add(&r->lost, i);
            if (made_up(saves[i].stamp))
                forget(r, i);
        }
    if (r->scanned > disk->count)
        r->scanned = disk->count;
    let_go(r);
    r->whole = (struct set){ 0 };
    r->d->cut = r->d->refuse = 0;
    r->cut = r->refuse = 0;
}

static void start(struct replica* r) {
    while (!boot(r))
        lose_power(r);
    scan(r);
}

/* ---- operations ---- */

static int64_t branch_shown(const struct replica* r, const char* name, bool twin) {
    size_t      n = 0;
    const char* s = section(r->shown, 0, &n);
    char        word[32];
    int         w = snprintf(word, sizeof word, twin ? " 1/%s [" : " 1/%s#", name);
    const char* at = s ? memmem(s, n, word, (size_t)w) : NULL;
    at = at ? strchr(at, '#') : NULL;
    return at ? atoll(at + 1) : 0;
}

static int stops; /* cuts and refusals that struck in this scenario */

/* Of every process. */
static struct {
    _Atomic uint64_t scenarios, ops, deliveries, shows, boots, cuts, answers[KINDS][20];
    _Atomic uint64_t short_of[3], made_room; /* scenarios that ended so */
    _Atomic uint64_t taken_up;               /* late revisions that got a branch at the end */
    _Atomic uint64_t digest;                 /* of every answer, so that two runs can be compared */
}* totals;

/* Give the device far bytes and ask it to take them, from any writer or by a
 * grant that names this one and the IDs of its new files. */
static bool pass_on(
    struct replica* r,
    int             op,
    bool            whole,
    const uint8_t*  record,
    const uint8_t*  bytes,
    uint32_t        size) {
    if (size > INCOMING_MAX)
        fail("limit: %u bytes are too long to carry", size);
    memcpy(r->d->incoming, bytes, size);
    r->d->incoming_size = size;
    int64_t        first = first_id(word_at(record + 40), word_at(record + 48));
    struct command c = {
        .op = op,
        .a = size,
        .b = first,
        .c = first + BOOT_IDS - 1,
        .number = word_at(record + 64),
        .len = whole ? 0 : 16
    };
    memcpy(c.data, record + 40, 16);
    return ask(r, c);
}

/* What the peer's frames answer (sys.fs.peer). */
enum { TAKEN = 0, WITHHELD = 2, REFUSED = 3, BLOCKED = 4, LACKING = 5, GONE = 7 };

/* The slot of a record in its device's journal. */
static int slot_of(const struct replica* r, int i) {
    int slot = 0;
    for (int k = 0; k < save_count; k++)
        slot += set_has(&r->have, k) && r->journal[k] < r->journal[i];
    return slot;
}

/* What the receiver has just asked for, from the device that offers the record
 * in this slot: a descriptor, then the file. 0 if that has an answer instead. */
static uint32_t contents(
    const struct replica* r,
    struct replica*       from,
    int                   slot,
    bool                  whole,
    uint8_t               body[INCOMING_MAX]) {
    struct command c = { .op = 22, .a = slot, .b = whole, .len = 32 };
    for (int k = 0; k < 32; k++)
        sscanf(r->d->answer + 4 + 2 * k, "%2hhx", &c.data[k]);
    if (!ask(from, c))
        fail("fault: an offer met a planned cut");
    uint32_t n = 0;
    if (status_of(from) == 0)
        for (const char* hex = from->d->answer + 4; *hex != '\n'; hex += 2)
            if (n == INCOMING_MAX || sscanf(hex, "%2hhx", &body[n++]) != 1)
                fail("answer: no contents: %.80s", hex);
    return n;
}

/* One record goes from one device to another by the frames of a paired link,
 * with the contents that the receiver asks for. False when the power went at
 * the receiver. A sender that has no such contents ends the offer. */
static bool deliver(struct replica* r, struct replica* from, int i, int* status) {
    const struct disk* disk = &from->d->disk;
    int                slot = slot_of(from, i);
    bool               whole = made_up(saves[i].stamp);
    totals->deliveries++;
    if (!ask(from, (struct command){ .op = 18, .a = slot, .b = whole }))
        fail("fault: an offer met a planned cut");
    if (status_of(from) != 0 || file_of(from) != slot)
        fail(
            "offer: device %d does not offer %s in slot %d: %s",
            (int)(from - replica),
            save_name(i),
            slot,
            from->d->answer);
    if (disk->durable <= from->journal[i])
        fail("not durable: device %d sends %s before it is", (int)(from - replica), save_name(i));
    uint8_t  record[INCOMING_MAX], body[INCOMING_MAX];
    uint32_t size = disk->commit[from->journal[i]].size, n = 0;
    bool     had = set_has(&r->have, i);
    if (size > sizeof record)
        fail("limit: a record too long to carry");
    memcpy(record, disk->arena + disk->commit[from->journal[i]].at, size);
    if (!pass_on(r, 23, whole, record, record, size))
        return false;
    while ((*status = status_of(r)) == LACKING) {
        n = contents(r, from, slot, whole, body);
        if (status_of(from) != 0) {
            if (!gave_up(from))
                fail(
                    "contents refused: device %d has all contents and answers %d for those of %s",
                    (int)(from - replica),
                    status_of(from),
                    save_name(i));
            if (status_of(from) != GONE) { /* an open branch needs them there */
                set_add(&r->unsent, i);
                break;
            }
            for (int64_t id = 0; (id = next_branch(from->shown, id)) != 0;) {
                size_t      n = 0;
                const char* shown = section(from->shown, id, &n);
                struct set  covers = covers_of(shown, n);
                if (set_has(&covers, i) || (!saves[i].branch && saves[i].file == id))
                    fail(
                        "given up in use: device %d says so of contents of %s, which branch %lld "
                        "has there",
                        (int)(from - replica),
                        save_name(i),
                        (long long)id);
            }
            if (r->lacks == LACKS_MAX)
                fail("limit: too many contents given up");
            r->lack[r->lacks].save = i;
            memcpy(r->lack[r->lacks++].digest, from->d->command.data, 32);
            if (!pass_on(r, 25, whole, record, record, 0))
                return false;
            continue;
        }
        if (!pass_on(r, 24, whole, record, body, n))
            return false;
    }
    scan(r);
    bool refused = r->refuse && r->d->writes >= r->d->refuse;
    if (*status == BLOCKED && !refused) {
        char* const* h = held[r - replica];
        const bool   open = h[0] || h[1];
        if (!show(r))
            fail("fault: a look met a planned cut");
        if (open && !h[0] && !h[1]) /* the look closed them, so there is more room */
            return deliver(r, from, i, status);
    }
    if (*status == BLOCKED && !refused && !fits(r, from, i))
        r->blocked = true;
    else if ((*status == REFUSED || *status == BLOCKED) && !refused)
        fail(
            "refused record: device %d answers %d to %s of device %d and shows\n%s",
            (int)(r - replica),
            *status,
            save_name(i),
            (int)(from - replica),
            r->shown);
    if (*status == TAKEN && !set_has(&r->have, i))
        fail("journal: device %d took %s and does not have it", (int)(r - replica), save_name(i));
    if (*status != TAKEN && set_has(&r->have, i) != had)
        fail(
            "journal: device %d answers %d to %s and has it",
            (int)(r - replica),
            *status,
            save_name(i));
    return true;
}

/* ---- somebody who lies ---- */

/* The other end of a link need not be a Garden. Here it has every record of
 * one device and makes up another from one of them, in the name of a writer
 * that no device is. A receiver may take what such a writer could have done,
 * and refuses the rest. Either way it goes on, and whatever it took it keeps
 * after a restart and passes on to devices that take it too. */
#define LIES_MAX 19 /* in a scenario; each has LIE_IDS File IDs */
#define LIE_IDS  5
#define TRIES    24 /* records made up until one is taken */

static int lies;

struct record {
    uint8_t  bytes[INCOMING_MAX];
    uint32_t size;
};

/* A part of a record that can be changed (sys.fs.group_wire, sys.fs.compact).
 * One of a list can also go or come twice, and count is where the list has its
 * length, in units of its items or, for the body of a branch, in bytes. */
struct part {
    uint32_t at, size;
    enum { BYTE, NUMBER, COUNT, FILE_ID, NEW_ID, TOKEN, WRITER, ROW, PART_TYPES } type;
    uint32_t count, width, unit;
    bool     end; /* nothing yet, after the last of a list */
};
static struct part parts[512];
static uint32_t    part_count;

static uint32_t uint_at(const struct record* f, uint32_t at, uint32_t size) {
    uint32_t v = 0;
    if (at <= f->size && size <= f->size - at)
        memcpy(&v, f->bytes + at, size);
    return v;
}

static void part(const struct record* f, struct part p) {
    if (part_count < sizeof parts / sizeof *parts && p.at <= f->size
        && (p.end || p.size <= f->size - p.at))
        parts[part_count++] = p;
}

static void one(const struct record* f, uint32_t at, uint32_t size, int type) {
    part(f, (struct part){ .at = at, .size = size, .type = type });
}

static void some_bytes(const struct record* f, uint32_t at, uint32_t n) {
    for (uint32_t i = 0; i < n && at + i < f->size; i++)
        one(f, at + i, 1, BYTE);
}

/* Tokens or File IDs, one after another. Where the next part starts. */
static uint32_t several(
    const struct record* f,
    uint32_t             at,
    uint32_t             n,
    int                  type,
    uint32_t             count,
    uint32_t             width,
    uint32_t             unit) {
    struct part p = { at, type == TOKEN ? 24 : 8, type, count, width, unit, false };
    for (uint32_t i = 0; i < n && p.at < f->size; i++, p.at += p.size)
        part(f, p);
    p.end = true;
    part(f, p);
    return p.at;
}

static void take_apart(const struct record* f) {
    uint32_t end = f->size - 24, at;
    part_count = 0;
    one(f, 7, 1, BYTE);   /* the version */
    one(f, 8, 8, NUMBER); /* the request, by client and number */
    one(f, 16, 8, NUMBER);
    one(f, 24, 1, BYTE); /* the filesystem */
    one(f, 40, 24, WRITER);
    one(f, 64, 8, FILE_ID); /* the scope of the grant */
    if (uint_at(f, f->size - 4, 4) == 8) {
        one(f, 72, 8, word_at(f->bytes + 80) ? NEW_ID : FILE_ID);
        one(f, 80, 8, FILE_ID); /* the folder of a new file */
        one(f, 88, 8, NUMBER);  /* created and modified */
        one(f, 96, 8, NUMBER);
        one(f, 104, 2, COUNT); /* of tips, and the bytes of a name and a body */
        one(f, 106, 1, COUNT);
        one(f, 107, 1, COUNT);
        at = several(f, 108, uint_at(f, 104, 2), TOKEN, 104, 2, 1);
        some_bytes(f, at, f->bytes[106]);
        at += f->bytes[106];
        if (f->bytes[107] >= 8 && at < end && !memcmp(f->bytes + at, "GRDNREV2", 8)) {
            one(f, at, 1, BYTE);
            several(f, at + 8, (f->bytes[107] - 8) / 24, TOKEN, 107, 1, 24);
        }
    } else {
        one(f, 72, 8, NUMBER); /* the operation, the file, its folder and flags */
        one(f, 80, 8, FILE_ID);
        one(f, 88, 8, FILE_ID);
        one(f, 96, 8, NUMBER);
        one(f, 104, 24, TOKEN); /* the revision that it replaces */
        for (uint32_t k = 128; k < 144; k += 4)
            one(f, k, 4, COUNT); /* of tips, rows, files removed and bytes of a name */
        at = several(f, 144, uint_at(f, 128, 4), TOKEN, 128, 4, 1);
        at = several(f, at, uint_at(f, 136, 4), FILE_ID, 136, 4, 1);
        some_bytes(f, at, uint_at(f, 140, 4));
        at += uint_at(f, 140, 4);
        for (uint32_t i = uint_at(f, 132, 4); i > 0 && at < end; i--) {
            uint32_t text = uint_at(f, at + 136, 2) + uint_at(f, at + 138, 2);
            one(f, at, 8, NUMBER); /* the row of its folder */
            one(f, at + 8, 8, word_at(f->bytes + 88) ? NEW_ID : FILE_ID);
            /* Then what it is an alias of. No scenario has one. */
            one(f, at + 40, 1, BYTE); /* the blob and its descriptor */
            one(f, at + 72, 1, BYTE);
            one(f, at + 80, 8, NUMBER);
            one(f, at + 88, 8, NUMBER);
            one(f, at + 104, 1, BYTE);
            one(f, at + 136, 2, COUNT); /* the bytes of its name and kind */
            one(f, at + 138, 2, COUNT);
            some_bytes(f, at + 140, text);
            part(f, (struct part){ at, 140 + text, ROW, 132, 4, 1, false });
            at += 140 + text;
        }
    }
    uint32_t parents = uint_at(f, end + 16, 4);
    if (parents < end / 24)
        several(f, end - 24 * parents, parents, TOKEN, end + 16, 4, 1);
    one(f, end, 8, FILE_ID); /* the branch, when, how many parents and the form */
    one(f, end + 8, 8, NUMBER);
    one(f, end + 16, 4, COUNT);
    one(f, end + 20, 4, COUNT);
}

static uint64_t whim; /* what the liar's choices come from, beside the seed's dice */
static uint32_t choose(uint32_t n) {
    whim = whim * UINT64_C(6364136223846793005) + UINT64_C(1442695040888963407);
    return (uint32_t)(whim >> 33) % n;
}

static int64_t other_number(int64_t v) {
    static const int64_t some[] = {
        0, 1, 2, 3, 4, 5, 6, 7, 8, 16, 32, 64, 128, 256, -1, INT64_MAX, INT64_MIN, INT64_MAX - 1
    };
    uint32_t k = choose(24);
    return k < 18 ? some[k]
         : k < 22 ? (int64_t)((uint64_t)v + (k < 20 ? 1 : UINT64_MAX))
                  : v ^ (INT64_C(1) << choose(63));
}

/* The value of a part, changed. A name or a new file's ID is never that of
 * another record or file, unless the receiver has that one and so refuses this.
 * If two devices heard different ones, nothing could bring them together. */
static void change(struct record* f, struct part p, const struct replica* r) {
    uint8_t*           at = f->bytes + p.at;
    const struct save* some = &saves[choose((uint32_t)save_count)];
    int64_t            v = p.size == 8 ? word_at(at) : 0;
    if (p.size <= 4)
        v = uint_at(f, p.at, p.size);
    switch (p.type) {
        case ROW:
        case BYTE: {
            static const uint8_t odd[] = { 0, '/', '.', 'a', 'b', 'd', 0x80, 0xFF };
            *at = choose(2) ? odd[choose(8)] : *at ^ (uint8_t)(1 << choose(8));
            return;
        }
        case FILE_ID:
            v = !choose(3) ? other_number(v)
              : !choose(4) ? word_at(f->bytes + (uint_at(f, f->size - 4, 4) == 8 ? 72 : 80))
              : choose(2)  ? some->file
              : choose(2)  ? some->branch
                           : MAIN;
            break;
        case NEW_ID: {
            const int64_t first = first_id(LIAR, 1);
            const int64_t ids[] = { 0, 1, -1, MAIN, first - 1 - lies, first + BOOT_IDS + lies };
            v = ids[choose(6)];
            for (int i = 0, any = (int)choose(3); any == 0 && i < save_count; i++)
                if (set_has(&r->have, i) && saves[i].file > 1 && choose(2))
                    v = saves[i].file;
            break;
        }
        case TOKEN: {
            uint32_t k = choose(8);
            if (k < 5)
                memcpy(at, some->stamp, 24);
            else if (k == 5)
                at[23] ^= 0x40; /* an event of the catalogue is a save, or the other way */
            else if (k == 6)
                memset(at, 0, 24);
            else
                at[choose(24)] ^= (uint8_t)(1 << choose(8));
            return;
        }
        case WRITER: {
            int64_t name[3] = { LIAR, 1, 1 + lies };
            switch (choose(5)) {
                case 0: name[0] = r - replica + 1, name[1] = r->boots; break;
                case 1: name[0] = name[1] = 0; break;
                case 2: name[2] = 0; break;
                case 3:
                    if (set_has(&r->have, (int)(some - saves)))
                        memcpy(name, some->stamp, 24);
                    break;
                default: name[2] ^= INT64_C(1) << (10 + choose(53));
            }
            memcpy(at, name, 24);
            return;
        }
        default: v = other_number(v);
    }
    memcpy(at, &v, p.size);
}

static char told[160]; /* what was made up, for a person */

static void alter(struct record* f, const struct replica* r) {
    take_apart(f);
    /* Its kind first, or nearly all would be bytes of names. */
    uint32_t    type = choose(PART_TYPES);
    struct part p = parts[choose(part_count)];
    for (int tries = 0; tries < 100 && p.type != type; tries++)
        p = parts[choose(part_count)];
    static const char* const name[] = {
        "byte", "number", "count", "file", "new ID", "stamp", "writer", "row"
    };
    const bool put = p.end || (p.count && choose(2));
    const bool more = p.end || (put && p.type != ROW && choose(2));
    size_t     n_told = strlen(told);
    snprintf(
        told + n_told,
        sizeof told - n_told,
        ", %s %s at %u",
        !put   ? "another"
        : more ? "one more"
               : "no",
        name[p.type],
        p.at);
    if (!put) {
        change(f, p, r);
        return;
    }
    uint32_t n = uint_at(f, p.count, p.width) + (more ? p.unit : -p.unit);
    if (f->size + p.size > INCOMING_MAX)
        return;
    memcpy(f->bytes + p.count, &n, p.width);
    uint8_t* at = f->bytes + p.at;
    if (more) {
        memmove(at + p.size, at, f->size - p.at);
        f->size += p.size;
        if (p.end) {
            memset(at, 0, p.size);
            change(f, p, r);
        } else if (choose(4)) {
            p.at += choose(2) ? p.size : 0;
            change(f, p, r);
        }
    } else {
        memmove(at, at + p.size, f->size - p.at - p.size);
        f->size -= p.size;
    }
}

/* The liar did the same at the same time by the same request, with files of its
 * own. False if that needs more of them than one lie has. */
static bool take_over(struct record* f) {
    const int64_t name[3] = { LIAR, 1, 1 + lies };
    int64_t       id = first_id(LIAR, 1) + LIE_IDS * lies;
    memcpy(f->bytes + 40, name, 24);
    take_apart(f);
    uint32_t file = uint_at(f, f->size - 4, 4) == 8 ? 72 : 80;
    for (uint32_t i = 0; i < part_count; i++)
        if (parts[i].type == NEW_ID) {
            int64_t old = word_at(f->bytes + parts[i].at);
            memcpy(f->bytes + parts[i].at, &id, 8);
            if (word_at(f->bytes + file) == old)
                memcpy(f->bytes + file, &id, 8);
            id++;
        }
    return id <= first_id(LIAR, 1) + LIE_IDS * (lies + 1);
}

/* What the receiver has taken is as it was sent. It was the liar's to write,
 * or one that the receiver had already. */
static void check_lie(const struct replica* r, const struct record* f, bool whole, bool had) {
    int n = (int)(r - replica), i = save_find(f->bytes + 40);
    if (i < 0 || !set_has(&r->have, i))
        fail("journal: device %d took a lie and does not have it", n);
    const struct commit* c = &r->d->disk.commit[r->journal[i]];
    if (c->size != f->size || memcmp(r->d->disk.arena + c->at, f->bytes, f->size))
        fail("another record: device %d keeps other bytes of %s than it got", n, save_name(i));
    if (had)
        return;
    if (word_at(f->bytes + 40) == n + 1 && word_at(f->bytes + 48) == r->boots)
        fail("own name: device %d took %s, which it never wrote", n, save_name(i));
    uint32_t count, others;
    int64_t  id = made(r, i, &count), first = first_id(LIAR, 1);
    if (count && !whole && (id < first || id + count > first + BOOT_IDS))
        fail("ID of another: device %d took file %lld of %s", n, (long long)id, save_name(i));
    for (int j = 0; count && j < save_count; j++)
        if (j != i && set_has(&r->have, j)) {
            int64_t other = made(r, j, &others);
            if (id < other + others && other < id + count)
                fail(
                    "one ID: device %d took file %lld of %s and of %s",
                    n,
                    (long long)id,
                    save_name(i),
                    save_name(j));
        }
}

/* One made-up record. Contents come right or damaged, or the liar says that
 * some of Main's are given up, though Main never closes. False when the power
 * went at the receiver. */
static bool try_lie(struct replica* r, struct replica* from, int i, bool change_it) {
    static struct record f, was;
    static uint8_t       body[INCOMING_MAX];
    const int            slot = slot_of(from, i);
    const struct commit* c = &from->d->disk.commit[from->journal[i]];
    was.size = c->size;
    memcpy(was.bytes, from->d->disk.arena + c->at, was.size);
    if (!take_over(&was))
        return true;
    f = was;
    told[0] = 0;
    /* Mostly one thing, so that nothing else is wrong with it. */
    for (uint32_t k = change_it ? 1 + choose(8) / 6 : 0; k > 0; k--)
        alter(&f, r);
    if (change_it && f.size == was.size && !memcmp(f.bytes, was.bytes, f.size))
        return true; /* changed to what it was */
    bool    small = uint_at(&f, f.size - 4, 4) == 8;
    int64_t branch = word_at(f.bytes + f.size - 24);
    if (!branch) {
        /* What goes into a folder here is a branch, by its birth or a move, and
         * into the folder of all branches. That one has no contents. The
         * filesystem allows other files, and branches in one another. No
         * scenario has any. */
        int64_t  parent = word_at(f.bytes + (small ? 80 : 88));
        uint32_t body = 108 + 24 * uint_at(&f, 104, 2) + f.bytes[106];
        bool     entry = small ? body + 8 <= f.size && !memcmp(f.bytes + body, "GRDNREV2", 8)
                               : word_at(f.bytes + 72) == 12;
        branch = word_at(f.bytes + (small ? 72 : 80));
        if (branch == 1 || (parent && (parent != 1 || !entry)))
            return true;
    }
    const int  known = save_find(f.bytes + 40);
    const bool had = known >= 0 && set_has(&r->have, known), whole = choose(2);
    if (!pass_on(r, 23, whole, f.bytes, f.bytes, f.size))
        return false;
    while (status_of(r) == LACKING) {
        uint32_t size = contents(r, from, slot, made_up(saves[i].stamp), body);
        if (branch == MAIN && (!size || !choose(4))) {
            if (!pass_on(r, 25, whole, f.bytes, f.bytes, 0))
                return false;
            continue;
        }
        if (!size)
            break;
        if (size > 64 && !choose(4))
            body[64 + choose(size - 64)] ^= 1;
        if (!pass_on(r, 24, whole, f.bytes, body, size))
            return false;
    }
    totals->answers[LIE][status_of(r)]++;
    scan(r);
    if (status_of(r) == TAKEN) {
        if (talk)
            printf("  a lie: %u bytes, %s%s\n", f.size, save_name(i), told);
        check_lie(r, &f, whole, had);
        lies++;
    } else {
        int stored = save_find(f.bytes + 40);
        if (!had && stored >= 0 && set_has(&r->have, stored))
            fail(
                "journal: device %d answers %d to %s and has it",
                (int)(r - replica),
                status_of(r),
                save_name(stored));
    }
    return true;
}

/* One after another until the receiver takes one. The last is a record that
 * some other device could have written. */
static bool lie(struct replica* r, struct replica* from, int which, int how) {
    int list[SAVES_MAX], n = 0;
    for (int i = 0; i < save_count; i++)
        if (set_has(&from->have, i))
            list[n++] = i;
    if (from == r || n == 0 || lies == LIES_MAX)
        return true;
    whim = (uint64_t)how * UINT64_C(0x9E3779B97F4A7C15);
    for (int k = 0; k < 4; k++) /* the first are alike for numbers near each other */
        choose(2);
    for (int k = TRIES, before = lies; k > 0 && lies == before; k--)
        if (!try_lie(r, from, list[which % n], k > 1))
            return false;
    return true;
}

/* Everything that one device has and another lacks, over and over until
 * nothing more goes in: oldest first, newest first, or shuffled. */
static bool sync_from(struct replica* r, struct replica* from, uint32_t order) {
    int      list[SAVES_MAX], n = 0;
    uint32_t mix = order * 2654435761u + 1;
    for (int i = 0; i < save_count; i++)
        if (set_has(&from->have, i) && !set_has(&r->have, i))
            list[n++] = i;
    for (int i = n - 1; i > 0; i--) {
        int j = order % 3 == 2 ? (int)((mix = mix * 1103515245u + 12345u) >> 16) % (i + 1)
              : order % 3 == 1
                  ? (n - 1 - i < i ? n - 1 - i : i)
                  : i;
        int t = list[i];
        list[i] = list[j];
        list[j] = t;
    }
    r->unsent = (struct set){ 0 };
    r->blocked = false;
    for (bool more = true; more;) {
        more = false;
        for (int k = 0; k < n; k++) {
            int status;
            if (set_has(&r->have, list[k]))
                continue;
            if (!deliver(r, from, list[k], &status))
                return false;
            more |= status == 0;
        }
    }
    for (int k = 0; k < n; k++)
        if (!set_has(&r->have, list[k]) && !r->refuse && !r->blocked && !set_any(&r->unsent))
            fail(
                "missing for good: device %d has all that device %d has but %s, and still answers "
                "Missing",
                (int)(r - replica),
                (int)(from - replica),
                save_name(list[k]));
    return true;
}

static void digest_of(const struct revision* v, uint8_t out[32]) {
    sha256(v->bytes, v->len, out);
}

static void put_revision(struct command* c, const struct revision* v) {
    memcpy(c->data + c->len, v->bytes, v->len);
    c->len += v->len;
}

/* The one record that an operation wrote, or -1. */
static int fresh_of(const struct replica* r, const struct set* had) {
    int fresh = -1;
    for (int i = 0; i < save_count; i++) {
        if (!set_has(&r->have, i) || set_has(had, i))
            continue;
        if (fresh >= 0)
            fail("journal: one operation on device %d wrote two records", (int)(r - replica));
        fresh = i;
    }
    return fresh;
}

/* A branch given this revision selects those of its saves that no other of
 * them follows, and so has them all. */
static bool selects(const char* s, size_t n, const struct revision* given) {
    struct revision now;
    if (!s || !revision_of(s, n, &now))
        return false;
    struct set covers = covers_of(s, n);
    for (uint32_t at = 8; at < now.len; at += 24)
        if (!memmem(given->bytes + 8, given->len - 8, now.bytes + at, 24))
            return false;
    for (uint32_t at = 8; at < given->len; at += 24)
        if (!set_has(&covers, save_find(given->bytes + at)))
            return false;
    return true;
}

/* Where a save goes: what it names, or where the file that was open is now. */
static char finished[128];

static const char* place(const struct op* o) {
    return o->kind == WRITE && *finished ? finished + 1 : paths[o->arg[1]];
}

/* After an acknowledged change: what it promised is there. */
static void check_done(
    const struct replica* r,
    const struct op*      o,
    const char*           before,
    int                   fresh,
    int64_t               file,
    int64_t               target) {
    int            n = (int)(r - replica);
    const int32_t* a = o->arg;
    if (r->d->disk.durable != r->d->disk.count)
        fail("not durable: device %d acknowledged %s before it was", n, save_name(fresh));
    int64_t id = saves[fresh].branch ? saves[fresh].branch : saves[fresh].file;
    if (o->kind != FORK && id != target)
        fail(
            "wrong branch: device %d, %s of branch %lld wrote %s of branch %lld",
            n,
            shape[o->kind].word,
            (long long)target,
            save_name(fresh),
            (long long)id);
    size_t      size = 0;
    const char* s = section(r->shown, id, &size);
    char        want[128];
    if ((o->kind == SAVE || o->kind == WRITE) && !unlisted(s, size, place(o))) {
        const char* name = save_name(fresh);
        snprintf(want, sizeof want, "#%lld ", (long long)file);
        const char* line = s ? memmem(s, size, want, strlen(want)) : NULL;
        char        value[32], heads[80];
        snprintf(value, sizeof value, " v%d", a[2]);
        snprintf(heads, sizeof heads, " <%s>", name);
        size_t len = line ? strcspn(line, "\n") : 0;
        if (!line || !memmem(line, len, value, strlen(value))
            || !memmem(line, len, heads, strlen(heads)))
            fail(
                "save not shown: device %d, branch %lld, %s of v%d in file %lld:\n%.*s",
                n,
                (long long)id,
                name,
                a[2],
                (long long)file,
                (int)size,
                s ? s : "");
        struct revision now;
        if (!revision_of(s, size, &now) || now.len != 32)
            fail(
                "save not shown: device %d, branch %lld does not select %s alone:\n%.*s",
                n,
                (long long)id,
                name,
                (int)size,
                s);
    }
    if (o->kind == PUBLISH || o->kind == FORK) {
        const struct revision* next = &registers[a[o->kind == FORK ? 1 : 2]];
        struct revision        was;
        struct revision        late;
        struct set             covers;
        for (int64_t at = 0;
             o->kind == FORK && (at = next_late(r->shown, at, &late, &covers)) != 0;)
            if (late.len == next->len && !memcmp(late.bytes, next->bytes, late.len))
                fail(
                    "still late: device %d has a branch with the late saves of %lld and offers "
                    "them again",
                    n,
                    (long long)at);
        if (!selects(s, size, next))
            fail(
                "publication not shown: device %d, branch %lld:\n%.*s",
                n,
                (long long)id,
                (int)size,
                s ? s : "");
        if (o->kind == PUBLISH) {
            const struct revision* reviewed = &registers[a[1]];
            s = section(before, id, &size);
            if (!s || !revision_of(s, size, &was) || was.len != reviewed->len
                || memcmp(was.bytes, reviewed->bytes, was.len))
                fail(
                    "stale publication: device %d, branch %lld showed %.*s",
                    n,
                    (long long)id,
                    (int)(s ? strcspn(s, "\n") : 0),
                    s ? s : "");
        }
    }
    if (o->kind == CLOSE && s)
        fail("close not shown: device %d still has branch %lld", n, (long long)id);
    if (o->kind == RENAME) {
        snprintf(want, sizeof want, "/%s#%lld ", names[a[1]], (long long)target);
        s = section(r->shown, 0, &size);
        if (!memmem(s, size, want, strlen(want)))
            fail(
                "rename not shown: device %d, branch %lld:\n%.*s",
                n,
                (long long)target,
                (int)size,
                s);
    }
}

/* A folder that one removed while another worked in it is there for as long as
 * something is in it. No record wrote the revision it has then. */
static bool restored(const struct entry* e) {
    return save_named(e->rest + 1, e->rest_size - e->body_size - 1) < 0;
}

/* An operation on a file did that and nothing else: the others on the branch
 * keep their place, contents and every alternative, resolved or not. */
static void check_files(
    const struct replica* r, const struct op* o, const char* before, int64_t branch, int64_t file) {
    size_t      a = 0, b = 0;
    const char* old = section(before, branch, &a);
    const char* now = section(r->shown, branch, &b);
    const char* path = place(o);
    bool        brings = o->kind == BRING, copies = brings || o->kind == COPY;
    const char* to = o->kind == MOVE || o->kind == COPY ? paths[o->arg[2]] : path;
    size_t      k = a;
    const char* from = old; /* the branch that a copy is of */
    if (brings && o->arg[0] < 0)
        from = section(elsewhere, MAIN, &k);
    else if (brings)
        from = section(before, branch_shown(r, names[o->arg[0] % NAMES], o->arg[0] >= NAMES), &k);
    int64_t      original = file_at(from, k, path), source = brings ? 0 : original;
    int64_t      replaced = copies || o->kind == MOVE ? file_at(old, a, to) : 0;
    const char*  wrong = NULL;
    struct entry e, f = { 0 };
    if (!old || !now)
        fail(
            "lost branch: device %d, %s: no branch %lld",
            (int)(r - replica),
            shape[o->kind].word,
            (long long)branch);
    if (replaced == source)
        replaced = 0;
    bool part = unlisted(old, a, path) || unlisted(old, a, to); /* of it is out of sight */
    for (const char* at = old; !wrong && entry_next(&at, old + a, &e);) {
        bool here = entry_of(now, b, e.id, &f);
        if (part) {
            if ((o->kind != MOVE || !under(old, a, e.id, source)) && !under(old, a, e.id, replaced))
                wrong = !here ? "is gone"
                      : same_place(&e, &f) && same_state(&e, &f)
                          ? NULL
                          : "changed";
        } else if (
            (o->kind == REMOVE && under(old, a, e.id, source))
            || (replaced && under(old, a, e.id, replaced)))
            wrong = here ? "is still there" : NULL;
        else if (!here)
            wrong = restored(&e) && source && under(old, a, source, e.id) ? NULL : "is gone";
        else if (e.id == source && o->kind == MOVE)
            wrong = same_bytes(e.body, e.body_size, f.body, f.body_size) ? NULL : "changed";
        else if (!same_place(&e, &f))
            wrong = "is elsewhere";
        else if (e.id == source && o->kind == KIND) {
            char   kind[32];
            size_t w = (size_t)snprintf(kind, sizeof kind, " kind v%d", 2 * o->arg[2]);
            if (!same_bytes(e.body, e.body_size - e.kind_size, f.body, f.body_size - f.kind_size)
                || !same_bytes(f.kind, f.kind_size, kind, w))
                wrong = "changed more or less than its kind";
        } else if (e.id != file || copies)
            wrong = same_state(&e, &f) ? NULL : "changed";
        else if (!same_bytes(e.kind, e.kind_size, f.kind, f.kind_size))
            wrong = "lost its kind";
    }
    char mine[128], theirs[128];
    if (!wrong && o->kind != REMOVE
        && (unlisted(old, a, to) ? entry_of(now, b, file, &f)
                                 : !path_in(now, b, file, 1, mine) || strcmp(mine + 1, to)))
    {
        e.id = file;
        wrong = "is not at the path it was given";
    }
    /* A copy has all that is in its source, with the contents and kind it showed. */
    part |= unlisted(from, k, path);
    for (const char* at = from; !wrong && !part && copies && entry_next(&at, from + k, &e);) {
        bool copied = !path_in(from, k, e.id, original, mine);
        for (const char* in = now; !copied && entry_next(&in, now + b, &f);)
            copied = path_in(now, b, f.id, file, theirs) && !strcmp(mine, theirs)
                  && same_bytes(e.body, e.value_size, f.body, f.value_size)
                  && same_bytes(e.kind, e.kind_size, f.kind, f.kind_size);
        wrong = copied ? NULL : "was not copied";
    }
    for (const char* at = now; !wrong && !part && entry_next(&at, now + b, &e);) {
        if (entry_of(old, a, e.id, &f) || e.id == file || under(now, b, file, e.id))
            continue;
        bool known = false; /* a copy has nothing else than its source */
        if (copies && path_in(now, b, e.id, file, mine))
            for (const char* in = from; !known && entry_next(&in, from + k, &f);)
                known = path_in(from, k, f.id, original, theirs) && !strcmp(mine, theirs);
        wrong = known ? NULL : "came from nowhere";
    }
    if (wrong)
        fail(
            "wrong file: device %d, %s, branch %lld: file %lld %s. It had\n%.*sand has\n%.*s",
            (int)(r - replica),
            shape[o->kind].word,
            (long long)branch,
            (long long)e.id,
            wrong,
            (int)a,
            old,
            (int)b,
            now);
}

static bool changes(int kind) {
    return kind <= KIND || kind == WRITE || kind == FINISH || kind == ARRIVE;
}

static bool sends(int kind) {
    return kind == SEND || kind == SYNC || kind == LIE;
}

/* The command for a local operation. */
static struct command command_of(struct replica* r, const struct op* o) {
    static const int code[KINDS] = {
        [SAVE] = 1,    [FORK] = 2,   [PUBLISH] = 3,  [CLOSE] = 4,    [RENAME] = 5, [REMOVE] = 6,
        [MOVE] = 7,    [COPY] = 8,   [KIND] = 9,     [LOOK] = 10,    [LATE] = 20,  [HOLD] = 11,
        [PIN] = 12,    [WRITE] = 13, [RELEASE] = 15, [COLLECT] = 17, [EDIT] = 26,  [CREATE] = 27,
        [FINISH] = 28, [BRING] = 29, [AWAIT] = 30
    };
    struct command c = {
        .op = code[o->kind],
        .a = o->arg[0],
        .b = o->arg[1],
        .c = o->arg[o->kind == FINISH ? 1 : 2],
        .number = ++r->number
    }; /* devices use the same request IDs */
    if (o->kind == FORK || o->kind == PIN)
        put_revision(&c, &registers[o->arg[1]]);
    if (o->kind == PUBLISH) {
        digest_of(&registers[o->arg[1]], c.data);
        c.len = 32;
        put_revision(&c, &registers[o->arg[2]]);
    }
    return c;
}

/* A receipt answers for the operation, after a lost reply or a restart too,
 * on the branch of the request and on no other. The file it names, or 0. It is
 * -1 if a made-up record gave the branch a name that can't be asked for. */
static int64_t check_receipt(struct replica* r, const struct op* o, int64_t number, int fresh) {
    if (o->kind == WRITE || o->kind == FINISH)
        return 0;
    bool    entry = o->kind == FORK || o->kind == PUBLISH || o->kind == CLOSE || o->kind == RENAME;
    int64_t where = entry ? -1 : o->arg[o->kind == BRING ? 2 : 0], file = 0;
    if (o->kind == ARRIVE)
        for (where = 0;
             where < 2 * NAMES
             && branch_shown(r, names[where % NAMES], where >= NAMES)
                    != held_branch[r - replica][o->arg[0]];)
            where++;
    for (int64_t at = plain ? 0 : -1; at < 2 * NAMES; at++) {
        if (at >= 0 && !branch_shown(r, names[at % NAMES], at >= NAMES))
            continue;
        if (!ask(r, (struct command){ .op = 16, .a = at, .number = number }))
            fail("fault: a look met a planned cut");
        bool here = at == where && fresh >= 0;
        if (here)
            file = file_of(r);
        if (status_of(r) != (here ? 0 : 1))
            fail(
                "receipt: device %d answers %d %s for a request that %s",
                (int)(r - replica),
                status_of(r),
                at == where ? "on its branch" : "on another branch",
                fresh >= 0 ? "was written" : "was not");
    }
    return fresh >= 0 && where == 2 * NAMES ? -1 : file;
}

/* After a restart a receipt still answers for each save the device made. */
static void check_receipts(struct replica* r) {
    for (int i = 0; i < save_count; i++) {
        if (!set_has(&r->have, i) || word_at(saves[i].stamp) != r - replica + 1)
            continue;
        const struct disk* disk = &r->d->disk;
        int64_t            number = word_at(disk->arena + disk->commit[r->journal[i]].at + 16);
        int64_t            at = saves[i].branch ? 0 : -1;
        while (at >= 0 && at < 2 * NAMES
               && branch_shown(r, names[at % NAMES], at >= NAMES) != saves[i].branch)
            at++;
        if (at == 2 * NAMES)
            continue; /* the branch is closed */
        if (!ask(r, (struct command){ .op = 16, .a = at, .number = number }))
            fail("fault: a look met a planned cut");
        if (status_of(r) != 0 || file_of(r) != saves[i].file)
            fail(
                "receipt: device %d answers %d and file %lld for %s, which it made for file %lld",
                (int)(r - replica),
                status_of(r),
                (long long)file_of(r),
                save_name(i),
                (long long)saves[i].file);
    }
}

/* Does an open branch keep all that a revision holds? Then it can be opened.
 * Main has its contents always, another branch if nothing came without. */
static bool vouched(const struct replica* r, const struct set* holds) {
    struct set missing = without(r);
    for (int64_t id = 0; (id = next_branch(r->shown, id)) != 0;) {
        size_t      n = 0;
        const char* s = section(r->shown, id, &n);
        struct set  covers = covers_of(s, n);
        if ((id == INT64_MAX || !set_meets(&missing, &missing)) && set_within(holds, &covers))
            return true;
    }
    return false;
}

/* Did an open branch come without some of what it holds? Only a closed branch
 * gives contents up, so its close is on its way, and nothing is saved there. */
static bool closing(const struct replica* r, int64_t id, const char* s, size_t n) {
    struct set missing = without(r), holds = covers_of(s, n);
    for (int i = 0; i < save_count; i++) /* also with too many saves to list, or as an entry */
        if ((saves[i].branch ? saves[i].branch : saves[i].file) == id)
            set_add(&holds, i);
    return id != INT64_MAX && set_meets(&missing, &holds);
}

/* Is all there that a copy of this file or folder needs? */
static bool readable(const char* s, size_t n, int64_t file) {
    struct entry e;
    for (const char* at = s; entry_next(&at, s + n, &e);)
        if (memmem(e.body, e.value_size, " unread ", 8) && under(s, n, e.id, file))
            return false;
    return true;
}

/* The folder that a path is in, or 0. */
static int64_t folder_at(const char* s, size_t n, const char* path) {
    char        folder[64];
    const char* last = strrchr(path, '/');
    snprintf(folder, sizeof folder, "%.*s", last ? (int)(last - path) : 0, path);
    return last ? file_at(s, n, folder) : 1;
}

/* The answers that an operation may have when the store refuses nothing, a
 * bit each. All that stands in its way is in what the device shows. */
static uint32_t answers_of(const struct replica* r, const struct op* o) {
    enum {
        OK = 1,
        MISSING = 1 << 1,
        INVALID = 1 << 2,
        CONFLICT = 1 << 3,
        FULL = 1 << 4,
        DENIED = 1 << 6,
        OFFLINE = 1 << 8,
        OCCUPIED = 1 << 9,
        UNAVAILABLE = 1 << 10,
        CYCLE = 1 << 13
    };
    const uint32_t unknown = OK | MISSING | OCCUPIED | UNAVAILABLE | CYCLE;
    const int32_t* a = o->arg;
    size_t         n = 0;
    const char*    s = section(r->shown, 0, &n);
    int            named = o->kind == HOLD ? a[1] : a[0];
    int64_t id = named < 2 * NAMES ? branch_shown(r, names[named % NAMES], named >= NAMES) : 0;
    switch (o->kind) {
        case SEND:
        case SYNC:
        case LIE:
        case RESTART: return ~0u;
        case COLLECT:
        case RELEASE: return OK;
        case FORK:
        case PIN:     {
            const struct revision* v = &registers[a[1]];
            bool                   here = true;
            for (uint32_t at = 8; at < v->len; at += 24)
                here &= set_has(&r->have, save_find(v->bytes + at));
            if (o->kind == FORK)
                return file_at(s, n, names[a[0]]) ? OCCUPIED
                     : !here                      ? MISSING
                     : !gave_up(r) || vouched(r, &contained[a[1]])
                         ? OK
                         : OK | MISSING;
            /* What an entry names can be opened. What only a branch or a join
             * selected may have no record that says so. */
            uint8_t digest_now[32];
            char    hex[65];
            digest_of(v, digest_now);
            for (int i = 0; i < 32; i++)
                snprintf(hex + 2 * i, 3, "%02x", digest_now[i]);
            bool named_here = v->len > 8 && memmem(s, n, hex, 64);
            return !here ? MISSING
                 : named_here && (!gave_up(r) || vouched(r, &contained[a[1]]))
                     ? OK
                     : OK | MISSING;
        }
        case LATE: {
            struct revision unused;
            struct set      covers;
            return next_late(r->shown, 0, &unused, &covers) ? OK : MISSING;
        }
        case EDIT:
        case CREATE: {
            /* An open session of a closed branch still opens what it shows. */
            int         d = (int)(r - replica);
            const char* path = paths[a[1]];
            if (!held[d][a[0]])
                return OFFLINE;
            if (pinned[d][a[0]])
                return DENIED;
            s = held[d][a[0]];
            n = strlen(s);
            return unlisted(s, n, path)                     ? unknown
                 : o->kind == CREATE && file_at(s, n, path) ? OCCUPIED
                 : forgone(s, n, file_at(s, n, path))
                     ? UNAVAILABLE
                     : OK;
        }
        case WRITE: {
            int d = (int)(r - replica);
            if (!held[d][a[0]])
                return OFFLINE;
            if (pinned[d][a[0]])
                return DENIED;
            s = section(r->shown, held_branch[d][a[0]], &n);
            bool late = !s || closing(r, held_branch[d][a[0]], s, n);
            if (!s) { /* the session shows a closed branch as it was */
                s = held[d][a[0]];
                n = strlen(s);
            }
            return unlisted(s, n, paths[a[1]])               ? unknown & ~OK
                 : forgone(s, n, file_at(s, n, paths[a[1]])) ? UNAVAILABLE
                 : late                                      ? MISSING
                                                             : OK;
        }
        case BRING: {
            const char* path = paths[a[1]];
            int64_t     into = branch_shown(r, names[a[2] % NAMES], a[2] >= NAMES);
            size_t      m = 0;
            const char* t = section(r->shown, into, &m);
            if (!id || !into)
                return MISSING;
            s = section(r->shown, id, &n);
            bool late = closing(r, into, t, m);
            if (unlisted(s, n, path) || unlisted(t, m, path))
                return late ? unknown & ~OK : unknown;
            int64_t file = file_at(s, n, path), onto = file_at(t, m, path);
            if (!file)
                return MISSING;
            if (forgone(s, n, file))
                return UNAVAILABLE;
            /* The place is looked at first, then the contents. */
            char folder[64];
            snprintf(folder, sizeof folder, "%.*s", (int)strcspn(path, "/"), path);
            if (strchr(path, '/') && !file_at(t, m, folder))
                return MISSING;
            const uint32_t done = !readable(s, n, file) ? UNAVAILABLE : late ? MISSING : OK;
            struct entry   e;
            if (plain && onto == file)
                return OCCUPIED; /* in a project that can be another branch's version */
            for (const char* at = t; onto && entry_next(&at, t + m, &e);)
                if (e.parent == onto)
                    return OCCUPIED;
            return onto && forgone(t, m, onto) ? done | OCCUPIED : done;
        }
        case AWAIT:
        case FORGE:
        case ARRIVE: {
            int                   d = (int)(r - replica);
            const struct arrival* w = &arrivals[d][a[0]];
            const char*           path = paths[o->kind == AWAIT ? a[1] : w->path];
            if (!held[d][a[0]])
                return OFFLINE;
            if (pinned[d][a[0]])
                return DENIED;
            s = held[d][a[0]];
            n = strlen(s);
            uint32_t done = OK;
            if (o->kind != AWAIT) {
                const char* t = section(r->shown, held_branch[d][a[0]], &n);
                done = !t || closing(r, held_branch[d][a[0]], t, n) ? MISSING : OK;
                n = strlen(s);
                if (w->moved || folder_at(s, n, path) != w->parent)
                    done = CONFLICT;
                else if (w->away)
                    done |= CONFLICT;
                if (o->kind == FORGE) /* the place is looked at first */
                    done = DENIED | (done & CONFLICT);
            }
            if (unlisted(s, n, path))
                return done == OK ? unknown | CONFLICT : (unknown & ~OK) | CONFLICT | done;
            int64_t      onto = file_at(s, n, path);
            struct entry e;
            if (!folder_at(s, n, path))
                return MISSING | (o->kind != AWAIT ? CONFLICT : 0);
            for (const char* at = s; onto && entry_next(&at, s + n, &e);)
                if (e.parent == onto)
                    return OCCUPIED | (done & CONFLICT);
            return onto && forgone(s, n, onto) ? done | OCCUPIED : done;
        }
        case FINISH: {
            /* It is saved over what was there when it was opened, or not at all. */
            int                d = (int)(r - replica);
            const struct edit* w = &edits[d][a[0]];
            char               path[128];
            struct entry       f;
            s = held[d][a[0]];
            n = strlen(s);
            if (!edit_path(w, s, n, path)) /* the file, or the folder of a new one */
                return w->file && forgoes(s, n) ? MISSING | CONFLICT : MISSING;
            if (w->file) {
                if (w->changed
                    || (entry_of(s, n, w->file, &f)
                        && !same_bytes(
                            f.body + f.value_size,
                            f.body_size - f.value_size,
                            w->was,
                            strlen(w->was))))
                    return CONFLICT;
            } else {
                if (unlisted(s, n, path + 1))
                    return (unknown & ~OK) | CONFLICT;
                /* Under the folder itself. Another can have its name by now. */
                if (file_from(s, n, w->parent, w->name))
                    return w->create ? OCCUPIED : CONFLICT;
                snprintf(path, sizeof path, "%.*s", (int)strcspn(w->name, "/"), w->name);
                if (file_from(s, n, w->parent, path))
                    return CONFLICT;
            }
            uint32_t also = revised(r, w, s, n, held_branch[d][a[0]]) ? CONFLICT : 0;
            s = section(r->shown, held_branch[d][a[0]], &n);
            return also | (!s || closing(r, held_branch[d][a[0]], s, n) ? MISSING : OK);
        }
        default: break;
    }
    if (!id)
        return MISSING;
    if (o->kind == HOLD)
        return OK;
    if (o->kind == CLOSE)
        return id == INT64_MAX ? INVALID : OK; /* Main stays */
    if (o->kind == RENAME)
        return file_at(s, n, names[a[1]]) ? OCCUPIED : OK;
    /* A branch with more saves to join than a revision names has none until
     * somebody saves there. */
    struct revision now;
    s = section(r->shown, id, &n);
    bool full = !revision_of(s, n, &now);
    if (o->kind == LOOK)
        return full ? FULL : OK;
    if (o->kind == PUBLISH) {
        const struct revision* next = &registers[a[2]];
        struct set             covers = covers_of(s, n);
        uint32_t               may = full ? FULL : 0;
        for (uint32_t at = 8; at < next->len; at += 24)
            if (!set_has(&r->have, save_find(next->bytes + at)))
                may |= MISSING;
        if (full || now.len != registers[a[1]].len
            || memcmp(now.bytes, registers[a[1]].bytes, now.len)
            || !set_within(&covers, &contained[a[2]]))
            may |= CONFLICT;
        return may ? may : !gave_up(r) || vouched(r, &contained[a[2]]) ? OK : OK | MISSING;
    }
    if (unlisted(s, n, paths[a[1]])
        || ((o->kind == MOVE || o->kind == COPY) && unlisted(s, n, paths[a[2]])))
        /* What is there already changes nothing, and that is no save. */
        return o->kind == KIND || (o->kind == MOVE && a[1] == a[2]) ? unknown : unknown & ~OK;
    const uint32_t done = closing(r, id, s, n) ? MISSING : OK;
    int64_t        file = file_at(s, n, paths[a[1]]);
    struct entry   e;
    if (!file)
        return o->kind == SAVE ? done : MISSING;
    if (forgone(s, n, file))
        return UNAVAILABLE;
    if (o->kind == SAVE)
        return done;
    if (o->kind == KIND) {
        char   kind[32];
        size_t w = (size_t)snprintf(kind, sizeof kind, " kind v%d", 2 * a[2]);
        return entry_of(s, n, file, &e) && same_bytes(e.kind, e.kind_size, kind, w) ? OK : done;
    }
    if (o->kind == MOVE || o->kind == COPY) {
        char folder[64];
        snprintf(folder, sizeof folder, "%s", paths[a[2]]);
        char* last = strrchr(folder, '/');
        if (last)
            *last = 0;
        int64_t parent = last ? file_at(s, n, folder) : 1;
        if (!parent)
            return MISSING;
        if (o->kind == MOVE && under(s, n, parent, file))
            return CYCLE;
        int64_t onto = file_at(s, n, paths[a[2]]);
        if (o->kind == COPY && onto == file)
            return OCCUPIED;
        if (onto != file && forgone(s, n, onto))
            return done | OCCUPIED; /* by what is in it, and that isn't listed */
        if (onto == file)
            return OK; /* it is there already, which is no save */
        for (const char* at = s; onto && entry_next(&at, s + n, &e);)
            if (e.parent == onto)
                return OCCUPIED;
    }
    return done;
}

/* Those answers with what the limits add. A view opens whole or not at all,
 * and a new file needs a place in it, once it is saved. */
static uint32_t limited(const struct replica* r, const struct op* o, uint32_t may) {
    enum { OK = 1, MISSING = 1 << 1, FULL = 1 << 4 };
    const int32_t* a = o->arg;
    int            d = (int)(r - replica);
    if (sends(o->kind) || o->kind == RESTART || o->kind == EDIT || o->kind == CREATE
        || o->kind == AWAIT || o->kind == FORGE)
        return may;
    if (set_size(&r->have) == journal_most && changes(o->kind))
        may |= FULL;
    if (r->left < 2 && changes(o->kind)) /* a rename can take a place as well */
        may |= FULL;
    if (o->kind == PUBLISH || o->kind == FORK || o->kind == PIN) {
        const int   reg = a[o->kind == PUBLISH ? 2 : 1];
        const char* text = text_of(&registers[reg]);
        int64_t     more = 1 + births(&contained[reg], -1), into = 0; /* at most */
        if (o->kind == PUBLISH)
            into = branch_shown(r, names[a[0] % NAMES], a[0] >= NAMES);
        if (text) {
            size_t       n = 0;
            const char*  s = section(r->shown, into, &n);
            struct entry e, unused;
            more = o->kind == PIN; /* its root */
            for (const char* at = text; entry_next(&at, text + strlen(text), &e);)
                more += o->kind == PIN || (into && !entry_of(s, n, e.id, &unused));
        }
        const bool open = o->kind == PIN || (o->kind == PUBLISH && in_session(d, into));
        return more <= files_most && (!open || more <= r->room) ? may : may | FULL;
    }
    bool    in_slot = o->kind == WRITE || o->kind == FINISH || o->kind == ARRIVE;
    int     from = a[o->kind == HOLD];
    int64_t views[2] = { in_slot ? 0 : branch_shown(r, names[from % NAMES], from >= NAMES) };
    if (o->kind == BRING)
        views[1] = branch_shown(r, names[a[2] % NAMES], a[2] >= NAMES);
    if (o->kind == CLOSE || o->kind == RENAME || o->kind == LOOK || o->kind == LATE
        || o->kind == COLLECT || o->kind == RELEASE || (in_slot && !held[d][a[0]]))
        return may;
    int64_t need = 0;
    for (int v = 0; v < 2; v++) {
        bool        open = !views[v] || (v == 1 && views[1] == views[0]) || in_session(d, views[v]);
        size_t      n = 0;
        const char* s = open ? NULL : section(r->shown, views[v], &n);
        need += s ? rows_of(s, n) : 0;
    }
    if (need > r->room)
        return FULL | (may & MISSING);
    int64_t     into = o->kind == BRING ? views[1] : views[0], file = 0;
    size_t      n = 0;
    const char* s = in_slot ? held[d][a[0]] : section(r->shown, into, &n);
    n = in_slot ? strlen(s) : n;
    const int64_t now = rows_of(s, n), all = births(&r->have, -1);
    int64_t       more = 0, changed = 1; /* new files, and others that it changes */
    bool          over = false;          /* a copy takes the place of a file */
    bool          known = true;
    if (o->kind == SAVE || o->kind == WRITE) {
        char way[32];
        for (const char* at = paths[a[1]]; at; at = strchr(at + 1, '/')) {
            const char* end = strchr(at + 1, '/');
            snprintf(
                way,
                sizeof way,
                "%.*s",
                (int)(end ? end - paths[a[1]] : (long)strlen(paths[a[1]])),
                paths[a[1]]);
            more += s && !file_at(s, n, way);
        }
        known = s && !unlisted(s, n, paths[a[1]]);
    } else if (o->kind == FINISH && !edits[d][a[0]].file)
        more = 1 + (strchr(edits[d][a[0]].name, '/') != NULL);
    else if (o->kind == ARRIVE) {
        const char*  f = section(elsewhere, MAIN, &n);
        struct entry e;
        file = file_at(f, n, paths[arrivals[d][a[0]].path]);
        over = file_at(s, strlen(s), paths[arrivals[d][a[0]].path]) != 0;
        for (const char* at = f; entry_next(&at, f + n, &e);)
            more += under(f, n, e.id, file);
    } else if (o->kind == COPY || o->kind == BRING) {
        over = s && file_at(s, n, paths[o->kind == COPY ? a[2] : a[1]]);
        const char* f = section(r->shown, views[0], &n);
        file = f ? file_at(f, n, paths[a[1]]) : 0;
        struct entry e;
        for (const char* at = f; file && entry_next(&at, f + n, &e);)
            more += under(f, n, e.id, file);
        known = f && !forgoes(f, n);
    }
    if (o->kind == REMOVE) {
        const char*  f = section(r->shown, views[0], &n);
        struct entry e;
        file = f ? file_at(f, n, paths[a[1]]) : 0;
        for (const char* at = f; file && entry_next(&at, f + n, &e);)
            changed += under(f, n, e.id, file);
    }
    if (o->kind == MOVE) { /* it can settle where the folders around it are */
        const char* f = section(r->shown, views[0], &n);
        changed += rows_of(f, n);
    }
    if (r->left <= more + changed)
        may |= FULL;
    /* All files that there are would fit. */
    known |= need + all < r->room && all + more < files_most;
    if (need + more > r->room || now + more - over > files_most)
        return (may & ~(uint32_t)(known ? OK : 0)) | FULL;
    return known ? may : may | FULL;
}

static void join_registers(const struct op* o) {
    struct revision a = registers[o->arg[0]], b = registers[o->arg[1]];
    if (a.len < 32 || b.len < 32 || a.len + b.len - 8 > 80)
        return;
    /* Tokens are ordered as three numbers. */
    uint8_t tips[3][24];
    int     n = 0;
    for (int k = 0; k < 2; k++) {
        const struct revision* v = k ? &b : &a;
        for (uint32_t at = 8; at < v->len; at += 24) {
            int i = 0;
            while (i < n && memcmp(tips[i], v->bytes + at, 24))
                i++;
            if (i == n)
                memcpy(tips[n++], v->bytes + at, 24);
        }
    }
    for (int i = 1; i < n; i++)
        for (int j = i; j > 0; j--) {
            uint64_t x[3], y[3];
            uint8_t  t[24];
            memcpy(x, tips[j - 1], 24);
            memcpy(y, tips[j], 24);
            if (x[0] < y[0] || (x[0] == y[0] && (x[1] < y[1] || (x[1] == y[1] && x[2] < y[2]))))
                break;
            memcpy(t, tips[j], 24);
            memcpy(tips[j], tips[j - 1], 24);
            memcpy(tips[j - 1], t, 24);
        }
    memcpy(registers[o->arg[0]].bytes + 8, tips, (size_t)n * 24);
    registers[o->arg[0]].len = 8 + 24 * (uint32_t)n;
    set_join(&contained[o->arg[0]], &contained[o->arg[1]]);
}

/* The saves on a branch, or those late for a closed one, as last shown. */
static struct set shown_covers(const struct replica* r, int64_t id) {
    size_t      n = 0;
    const char* s = section(r->shown, id, &n);
    return covers_of(s, n);
}
static struct set late_covers(const struct replica* r, int64_t id) {
    struct set      covers = { 0 };
    struct revision unused;
    for (int64_t at = 0; at != id && (at = next_late(r->shown, at, &unused, &covers)) != 0;)
        continue;
    return covers;
}

/* The other project, as if it had been made for this one copy: a file, or a
 * folder with files in it. Every other time two of those have one content. */
static void other_project(int32_t path, int32_t value) {
    static const int32_t in[PATHS][2] = {
        { 0, -1 }, { 1, -1 }, { 2, -1 }, { 3, -1 }, { 4, -1 }, { 5, -1 }, { 3, 4 }, { 5, -1 }
    };
    struct replica* r = &replica[OTHER];
    halt(r);
    r->boots = r->number = 0;
    r->d->time = INT64_C(1700000000000000000); /* so the same file is the same contents */
    r->d->disk.count = r->d->disk.durable = r->d->disk.used = 0;
    bool alive = boot(r);
    for (int i = 0; alive && i < 2 && in[path][i] >= 0; i++) {
        alive = ask(
            r,
            (struct command){
                1, 0, in[path][i], value + (value & 2 ? i : 0), ++r->number, 0, { 0 } });
        if (alive && status_of(r) != 0)
            fail("fault: the other project answers %d to a save", status_of(r));
    }
    if (!alive || !ask(r, (struct command){ .op = 19 }))
        fail("fault: the other project ended");
    free(elsewhere);
    elsewhere = text_copy(r->d->answer, strlen(r->d->answer));
}

static uint8_t  used[INCOMING_MAX]; /* the last packet that was sent */
static uint32_t used_size;

/* What it sends is signed for this one place. */
static uint32_t packet_for(struct replica* r, const struct arrival* w) {
    struct replica* from = &replica[OTHER];
    struct command  c = { .op = 31, .b = w->path, .len = 24 };
    memcpy(c.data, w->token, 24);
    if (!ask(from, c) || status_of(from) != 0)
        fail("fault: the other project answers %d to a copy", status_of(from));
    const char* hex = from->d->answer + 4;
    uint32_t    n = (uint32_t)strcspn(hex, "\n") / 2;
    if (n > INCOMING_MAX)
        fail("limit: a copy of %u bytes", n);
    for (uint32_t i = 0; i < n; i++) {
        unsigned byte;
        sscanf(hex + (size_t)2 * i, "%2x", &byte);
        r->d->incoming[i] = (uint8_t)byte;
    }
    r->d->incoming_size = n;
    return n;
}

/* The program that carries a packet can change a bit of it, or send one again
 * that was for another place. */
static uint32_t forged(struct replica* r, const struct arrival* w, int32_t how) {
    uint32_t n = packet_for(r, w);
    if (how < 900 || !used_size) {
        uint32_t bit = (uint32_t)how * 7919 % (8 * n);
        r->d->incoming[bit / 8] ^= (uint8_t)(1 << bit % 8);
        return n;
    }
    memcpy(r->d->incoming, used, used_size);
    return r->d->incoming_size = used_size;
}

/* Run what the operation asks of the device. False when the power went. */
static bool act(struct replica* r, const struct op* o, int64_t* number) {
    struct replica* from = &replica[o->arg[0] % DEVICES];
    if (o->kind == SYNC)
        return from == r || sync_from(r, from, (uint32_t)o->arg[1]);
    if (o->kind == SEND) {
        /* One of the records that the device lacks, or, from 900 on, any. */
        int list[SAVES_MAX], n = 0, status;
        for (int i = 0; i < save_count; i++)
            if (set_has(&from->have, i) && (o->arg[1] >= 900 || !set_has(&r->have, i)))
                list[n++] = i;
        return from == r || n == 0 || deliver(r, from, list[o->arg[1] % n], &status);
    }
    if (o->kind == LIE)
        return lie(r, from, o->arg[1], o->arg[2]);
    if (o->kind == RESTART) {
        halt(r); /* the machine stays on, and flushes nothing for it */
        let_go(r);
        r->d->cut = r->d->refuse = 0;
        start(r);
        return true;
    }
    struct command c = command_of(r, o);
    if (o->kind == ARRIVE || o->kind == FORGE) {
        const struct arrival* w = &arrivals[r - replica][o->arg[0]];
        uint32_t              size = o->kind == ARRIVE ? packet_for(r, w) : forged(r, w, o->arg[1]);
        memcpy(used, r->d->incoming, used_size = size);
        c = (struct command){ .op = 32, .a = o->arg[0], .b = size, .number = w->number };
    }
    *number = c.number;
    return ask(r, c);
}

/* Does this save need another place, now that the branch is closed? Not if a
 * closer saw it there, if an open branch here has it, or if somebody took it to
 * another branch than the one it was saved on. */
static bool missed(const struct replica* r, int64_t id, int save) {
    if (!saves[save].branch || !set_has(&r->have, save))
        return false;
    for (int i = 0; i < branch_count; i++) {
        const struct branch* b = &branches[i];
        size_t               size = 0;
        const char*          s = section(r->shown, b->id, &size);
        struct set           now = covers_of(s, size);
        if (b->id == id
                ? set_has(&b->let_go, save)
                : set_has(&now, save) || (b->id != saves[save].branch && set_has(&b->covers, save)))
            return false;
    }
    return true;
}

/* Did this save come to the branch from another one, with a save made there
 * that the device can't open? That one still hides it. */
static bool carried(struct replica* r, int64_t id, int save, const struct set* covers) {
    if (saves[save].branch == id)
        return false;
    for (int i = 0; i < save_count; i++)
        if (i != save && saves[i].branch == saves[save].branch && set_has(covers, i)
            && !look_at(r, i))
            return true;
    return false;
}

/* Does nobody miss this save, by what the device has heard? The closers saw it
 * on the branch, or it was saved there and somebody took it to another one. A
 * publication on the branch can make it late again. A made-up record can put it
 * on a branch without saying that its writer had seen it here, and then it is
 * still missed. */
static bool settled(const struct replica* r, int64_t id, int save) {
    const struct branch* b = branch_of(id);
    int                  assigned = 0; /* the branch's first revision, and publications */
    bool                 all = saves[save].branch == id, taken = false;
    for (int i = 0; i < save_count; i++)
        assigned += !saves[i].branch && saves[i].file == id && !set_has(&b->closes, i);
    for (int i = 0; i < DEVICES; i++)
        all &= set_within(&replica[i].have, &r->have);
    for (int i = 0; i < branch_count; i++) {
        bool said = branches[i].id != id && set_has(&branches[i].covers, save);
        for (int j = 0; said && j < save_count; j++)
            said = saves[j].branch || saves[j].file != branches[i].id || !made_up(saves[j].stamp);
        taken |= said;
    }
    return assigned < 2
        && ((set_within(&b->closes, &r->have) && set_has(&b->let_go, save)) || (all && taken));
}

/* A device that could open a late save with all it follows still can while
 * the save is late, however full its disk. One that it can't open is offered
 * once it can open none, so a save that is not offered counts until it is on a
 * branch or somebody closed one that had it. */
static void keep_late(struct replica* r) {
    struct set      whole = { 0 }, seen = { 0 }, covers;
    struct revision late;
    for (int64_t id = 0; (id = next_late(r->shown, id, &late, &covers)) != 0;) {
        int good = -1, bad = -1;
        for (uint32_t at = 8; at < late.len; at += 24) {
            int  save = save_find(late.bytes + at);
            bool can = opens(r, save);
            *(can ? &good : &bad) = save;
            if (settled(r, id, save))
                fail(
                    "not late: device %d offers %s of branch %lld, which nobody misses",
                    (int)(r - replica),
                    save_name(save),
                    (long long)id);
            set_add(&seen, save);
            if (can)
                set_add(&whole, save);
            else if (set_has(&r->whole, save))
                fail(
                    "late work dropped: device %d could open %s, which is still late",
                    (int)(r - replica),
                    save_name(save));
        }
        if (good >= 0 && bad >= 0)
            fail(
                "blocked late work: device %d offers %s of branch %lld, which it can open, "
                "together with %s, which it can't",
                (int)(r - replica),
                save_name(good),
                (long long)id,
                save_name(bad));
        for (int i = 0; bad >= 0 && i < save_count; i++)
            if ((set_has(&covers, i) || saves[i].branch == id) && missed(r, id, i)
                && !carried(r, id, i, &covers) && look_at(r, i))
                fail(
                    "hidden late work: device %d can open %s, which is late on branch %lld, and "
                    "offers %s, which it can't",
                    (int)(r - replica),
                    save_name(i),
                    (long long)id,
                    save_name(bad));
    }
    if (set_any(&r->whole))
        for (int i = 0; i < branch_count; i++) {
            size_t      size = 0;
            const char* s = section(r->shown, branches[i].id, &size);
            covers = covers_of(s, size);
            set_join(&seen, &covers);
            set_join(&seen, &branches[i].let_go);
        }
    for (int i = 0; i < SETS; i++)
        r->whole.bits[i] = whole.bits[i] | (r->whole.bits[i] & ~seen.bits[i]);
}

/* Contents written since then that no record names, so that no sweep would find
 * them. What was refused leaves none, not even some that an older record names,
 * since a sweep may be done with that one. A power cut can leave some, and so
 * can a store that fails to drop them, or a record that was refused on its way
 * here. That one comes again, for the same contents. */
static void check_named(const struct replica* r, uint32_t since, bool refused, const char* what) {
    const struct disk* disk = &r->d->disk;
    for (uint32_t i = since; i < disk->count; i++) {
        const struct commit* c = &disk->commit[i];
        bool                 named = c->size < 64 || memcmp(disk->arena + c->at, "GRDNBLB1", 8)
                                  || !memcmp(c->key, r->d->undropped, 32);
        for (uint32_t j = i + 1; j < disk->count; j++) /* written again, or dropped */
            named |= !memcmp(disk->commit[j].key, c->key, 32);
        for (uint32_t j = refused ? disk->count : 0; !named && j < disk->count; j++) {
            const struct commit* k = &disk->commit[j];
            named = k->size > 64 && !memcmp(disk->arena + k->at, "GRDNFIL", 7)
                 && (memmem(disk->arena + k->at, k->size, c->key, 32)
                     || memmem(disk->arena + k->at, k->size, disk->arena + c->at, 64));
        }
        if (!named)
            fail(
                "left over: device %d, %s: the store keeps %u bytes that no record "
                "names",
                (int)(r - replica),
                what,
                c->size - 64);
    }
}

static void perform(struct replica* r, const struct op* o) {
    char what[128];
    op_text(o, what, sizeof what);
    int n = (int)(r - replica);
    if (o->kind == JOIN) {
        join_registers(o);
        return;
    }
    /* A revision of no bytes is an ordinary file's body in the catalogue. */
    if ((o->kind == FORK || o->kind == PIN || o->kind == PUBLISH)
        && !registers[o->arg[o->kind == PUBLISH ? 2 : 1]].len)
        return;
    if (o->kind == FINISH && !edits[n][o->arg[0]].open)
        return;
    if (o->kind == ARRIVE || o->kind == FORGE) {
        if (!arrivals[n][o->arg[0]].open)
            return;
        other_project(arrivals[n][o->arg[0]].path, o->arg[1]);
    }
    if ((o->kind == CUT || o->kind == REFUSE) && (o->arg[0] >= ADDED || r->added == (int)o->kind))
        r->added = o->arg[0] >= ADDED ? (int)o->kind : -1;
    if (o->kind == CUT) { /* a save makes about four writes */
        r->cut = 1 + (uint32_t)o->arg[0] % (o->arg[0] < ADDED ? 5 : 24);
        r->keep = (uint32_t)o->arg[1];
        return;
    }
    if (o->kind == REFUSE) {
        static const int32_t codes[] = { SYS_E_DISK_FULL, SYS_E_IO, SYS_E_FULL };
        r->refuse = 1 + (uint32_t)o->arg[0] % (o->arg[0] < ADDED ? 5 : 24);
        r->refusal = o->arg[1] % 3;
        r->d->refusal = codes[r->refusal];
        return;
    }
    if (r->cut)
        r->d->cut = r->d->writes + r->cut;
    if (r->refuse)
        r->d->refuse = r->d->writes + r->refuse;
    memset(r->d->undropped, 0, 32);
    uint32_t   since = r->d->disk.count;
    struct set had = r->have;
    char*      before = text_copy(r->shown, strlen(r->shown));
    int64_t    number = 0, file = 0, target = 0;
    struct op  done = *o; /* what is checked: finishing is a write where the file is */
    *finished = 0;
    if (o->kind == FINISH) {
        const char* s = held[n][o->arg[0]];
        if (!edit_path(&edits[n][o->arg[0]], s, strlen(s), finished))
            *finished = 0;
        done = (struct op){ WRITE, o->dev, { o->arg[0], 0, o->arg[1] } };
    }
    if (o->kind == ARRIVE) /* a copy from no branch here */
        done = (struct op){ BRING, o->dev, { -1, arrivals[n][o->arg[0]].path, 0 } };
    if (o->kind == WRITE || o->kind == FINISH || o->kind == ARRIVE)
        target = held_branch[n][o->arg[0]];
    else if (o->kind == BRING)
        target = branch_shown(r, names[o->arg[2] % NAMES], o->arg[2] >= NAMES);
    else if (changes(o->kind) && o->kind != FORK)
        target = branch_shown(r, names[o->arg[0] % NAMES], o->arg[0] >= NAMES);
    uint32_t may = limited(r, o, answers_of(r, o));
    if (o->kind == HOLD)
        target = branch_shown(r, names[o->arg[1] % NAMES], o->arg[1] >= NAMES);
    bool alive = act(r, o, &number);
    int  status = -1;
    if (alive) {
        status = status_of(r);
        file = file_of(r);
        if (talk && !sends(o->kind) && o->kind != RESTART)
            printf("  answers %.*s\n", (int)strcspn(r->d->answer, "\n"), r->d->answer);
        if (o->kind != LIE && status >= 0 && status < 20)
            totals->answers[o->kind][status]++;
        for (int i = 0; o->kind == FORK && status == 0 && i < branch_count; i++)
            if (branches[i].id == file)
                fail(
                    "used ID: device %d gives a new branch the ID %lld, which a branch had",
                    n,
                    (long long)file);
        if ((o->kind == LOOK || o->kind == LATE) && status == 0) {
            const char* at = strchr(strchr(r->d->answer, ' ') + 1, ' ');
            char        line[256];
            snprintf(line, sizeof line, "revision 0 %.200s", at + 1);
            int to = o->arg[o->kind == LOOK];
            revision_of(line, strlen(line), &registers[to]);
            contained[to] = o->kind == LOOK ? shown_covers(r, file) : late_covers(r, file);
        }
        if (o->kind == EDIT || o->kind == CREATE || o->kind == FINISH)
            edits[n][o->arg[0]].open = false;
        if ((o->kind == EDIT || o->kind == CREATE) && status == 0) {
            const char*  s = held[n][o->arg[0]];
            struct edit* e = &edits[n][o->arg[0]];
            edit_opened(e, s, strlen(s), paths[o->arg[1]], o->kind == CREATE);
            e->had = r->have;
            if (unlisted(s, strlen(s), paths[o->arg[1]]))
                e->open = false; /* what it is saved over is out of sight */
            else if (file != e->file)
                fail(
                    "wrong file: device %d opened file %lld to %s and shows file %lld there",
                    n,
                    (long long)file,
                    what,
                    (long long)e->file);
        }
        if (o->kind == AWAIT || o->kind == ARRIVE || o->kind == FORGE)
            arrivals[n][o->arg[0]].open = false;
        if (o->kind == AWAIT && status == 0) {
            const char*     s = held[n][o->arg[0]];
            const char*     path = paths[o->arg[1]];
            struct arrival* w = &arrivals[n][o->arg[0]];
            *w = (struct arrival){
                .open = true,
                .away = unlisted(s, strlen(s), path),
                .blind = unlisted(s, strlen(s), path),
                .path = o->arg[1],
                .parent = folder_at(s, strlen(s), path),
                .onto = file_at(s, strlen(s), path),
                .number = number,
            };
            for (int i = 0; i < 24; i++) {
                unsigned byte;
                sscanf(r->d->answer + 4 + 2 * i, "%2x", &byte);
                w->token[i] = (uint8_t)byte;
            }
        }
        if (o->kind == HOLD || o->kind == PIN || o->kind == RELEASE) {
            edits[n][o->arg[0]].open = arrivals[n][o->arg[0]].open = false;
            free(held[n][o->arg[0]]);
            held[n][o->arg[0]] = NULL;
            if (status == 0 && o->kind != RELEASE) {
                held[n][o->arg[0]] = text_copy("", 0); /* until check_held */
                pinned[n][o->arg[0]] = o->kind == PIN;
                held_branch[n][o->arg[0]] = target;
            }
        }
    }
    bool refused = r->d->refuse && r->d->writes >= r->d->refuse;
    r->d->cut = r->d->refuse = 0;
    r->cut = r->refuse = 0;
    stops += (r->added == REFUSE && refused) || (r->added == CUT && !alive);
    r->added = -1;
    if (!alive) {
        totals->cuts++;
        if (talk)
            printf("  the power went\n");
        lose_power(r);
        start(r);
    }
    scan(r);
    if (!show(r))
        fail("fault: a look met a planned cut");
    totals->shows++;
    if (!alive || o->kind == RESTART)
        check_receipts(r);
    if (alive && status == 7 && !refused && !sends(o->kind))
        fail("damaged: device %d answers Damaged to %s", n, what);
    /* A refusal of the store says that there is no room, or that it failed. */
    if (refused && changes(o->kind))
        may |= 1 << 4 | 1 << 7;
    if (alive && !(may >> (status & 31) & 1))
        fail("wrong answer: device %d answers %d to %s", n, status, what);
    check_rest(r, before, &had, what);
    if (changes(o->kind)) {
        int fresh = fresh_of(r, &had);
        if (alive && (status == 0) != (fresh >= 0))
            fail(
                "acknowledged: device %d answers %d to %s and %s a record",
                n,
                status,
                what,
                fresh >= 0 ? "wrote" : "did not write");
        int64_t named = check_receipt(r, o, number, fresh);
        if (alive && fresh >= 0 && done.kind != WRITE && named >= 0 && named != file)
            fail(
                "receipt: device %d answered file %lld to %s and its receipt says %lld",
                n,
                (long long)file,
                what,
                (long long)named);
        /* Asked again, it has been done. */
        if (alive && o->kind == ARRIVE && status == 0 && held[n][o->arg[0]]) {
            struct command again = { .op = 30, .a = o->arg[0], .b = done.arg[1], .number = number };
            uint32_t       count = r->d->disk.count;
            if (!ask(r, again) || status_of(r) != 0 || file_of(r) != file
                || r->d->disk.count != count)
                fail(
                    "asked again: device %d, %s made file %lld and now answers %s",
                    n,
                    what,
                    (long long)file,
                    r->d->answer);
        }
        int64_t opened = o->kind == FINISH ? edits[n][o->arg[0]].file : 0;
        if (alive && status == 0 && opened && file != opened)
            fail(
                "wrong file: device %d saved file %lld, and %lld was open",
                n,
                (long long)file,
                (long long)opened);
        for (int i = 0; i < SLOTS && status == 0; i++)
            if (held[n][i] && held_branch[n][i] == target)
                edits[n][i].changed |= differs(r, before, target, edits[n][i].file);
        if (fresh >= 0 && (alive || (done.kind != WRITE && named >= 0 && !set_any(&r->lost)))) {
            if (!alive) /* it happened whole, and only its answer went */
                file = named;
            check_done(r, &done, before, fresh, file, target);
            if (saves[fresh].branch)
                check_files(r, &done, before, saves[fresh].branch, file);
        }
        if (o->kind == CLOSE && fresh >= 0) { /* also one whose answer the power took */
            struct branch* b = branch_of(saves[fresh].file);
            size_t         size = 0;
            const char*    s = section(before, b->id, &size);
            struct set     covers = covers_of(s, size);
            /* With more saves than a revision names it can't list them. */
            struct revision unused;
            for (int i = 0; !revision_of(s, size, &unused) && i < SETS; i++)
                covers.bits[i] = had.bits[i] & b->covers.bits[i];
            b->closed = true;
            set_join(&b->let_go, &covers);
            set_add(&b->closes, fresh);
        }
    }
    r->lost = (struct set){ 0 };
    check_held(r);
    int came = 0;
    for (int i = 0; sends(o->kind) && i < save_count; i++)
        came += set_has(&r->have, i) && !set_has(&had, i);
    for (int i = 0; i < SLOTS; i++) {
        struct arrival* w = &arrivals[n][i];
        const char*     s = held[n][i];
        if (!w->open || !s)
            continue;
        const char*  name = strrchr(paths[w->path], '/');
        struct entry folder;
        bool         seen = w->parent == 1 || entry_of(s, strlen(s), w->parent, &folder);
        seen = seen && !forgone(s, strlen(s), w->parent);
        /* Of several records that came at once only the last is seen. */
        w->away |= came > 1 || !seen;
        if (seen && !w->blind)
            w->moved |=
                file_from(s, strlen(s), w->parent, name ? name + 1 : paths[w->path]) != w->onto;
    }
    check_same(r);
    keep_late(r);
    /* Without branches, a change that the store refuses does leave some (issue 1108). */
    if (alive && !sends(o->kind) && !(plain && refused && status != 0 && changes(o->kind)))
        check_named(r, since, status != 0, what);
    free(before);
}

/* ---- making scenarios ---- */

static uint64_t dice;
static uint32_t roll(uint32_t n) {
    dice += UINT64_C(0x9E3779B97F4A7C15); /* splitmix64 */
    uint64_t z = dice;
    z = (z ^ z >> 30) * UINT64_C(0xBF58476D1CE4E5B9);
    z = (z ^ z >> 27) * UINT64_C(0x94D049BB133111EB);
    return (uint32_t)((z ^ z >> 31) % n);
}

/* What a seed decides once. It leaves out some kinds of operation, so that
 * the others meet more often, and uses few names and paths. */
struct maker {
    bool     plain;
    int      count;
    uint32_t weight[KINDS], sum, branch_max, path_max;
    /* What a person does next, one after another, with other things in between. */
    struct op plan[12]; /* the longest is plan_close with all its steps */
    int       planned;
};

static struct maker maker_of(uint64_t seed) {
    struct maker m = { .plain = seed % 5 == 0 };
    dice = seed;
    for (int k = 0; k < KINDS; k++)
        m.sum += m.weight[k] =
            (k == SAVE || k == LOOK || k == SEND || (k == LIE ? !roll(3) : roll(3)))
                    && !(m.plain && of_branches(k))
                ? shape[k].weight
                : 0;
    m.branch_max = m.plain ? 1 : 2 + roll(NAMES - 1);
    m.path_max = 1 + roll(PATHS);
    m.count = 8 + (int)roll(40);
    return m;
}

/* A branch that the device shows, nearly always. */
static int32_t pick_branch(const struct maker* m, const struct replica* r) {
    int32_t list[2 * NAMES], n = 0;
    for (int32_t i = 0; i < 2 * NAMES; i++)
        if (branch_shown(r, names[i % NAMES], i >= NAMES))
            list[n++] = i;
    return n && roll(20) ? list[roll((uint32_t)n)] : (int32_t)roll(m->branch_max);
}

/* A name for a new branch, mostly one that the device doesn't show. */
static int32_t pick_name(const struct maker* m, const struct replica* r) {
    int32_t name = (int32_t)roll(m->branch_max);
    for (int tries = 0; tries < 3 && branch_shown(r, names[name], false); tries++)
        name = (int32_t)roll(NAMES);
    return name;
}

static bool shows_late(const struct replica* r) {
    struct revision late;
    struct set      covers;
    return next_late(r->shown, 0, &late, &covers) != 0;
}

/* A path that the branch has, mostly. */
static int32_t pick_path(const struct maker* m, const struct replica* r, int32_t branch) {
    int32_t     list[PATHS], n = 0;
    size_t      size = 0;
    const char* s = section(
        r->shown, branch_shown(r, names[branch % NAMES], branch >= NAMES), &size);
    for (int32_t i = 0; s && i < PATHS; i++) {
        char        word[16];
        const char* leaf = strrchr(paths[i], '/');
        snprintf(word, sizeof word, "/%s#", leaf ? leaf + 1 : paths[i]);
        if (memmem(s, size, word, strlen(word)))
            list[n++] = i;
    }
    return n && roll(8) ? list[roll((uint32_t)n)] : (int32_t)roll(m->path_max);
}

/* Look at a branch and at one that holds all its saves, then publish the
 * second over the first. Or fork what a branch shows. */
static void plan(struct maker* m, const struct replica* r, struct op o) {
    size_t      n = 0, k = 0;
    int32_t     target = pick_branch(m, r), next = target;
    const char* s = section(r->shown, branch_shown(r, names[target % NAMES], target >= NAMES), &n);
    if (!s)
        return;
    struct set covers = covers_of(s, n);
    for (int tries = 0; tries < 8 && next == target; tries++) {
        int32_t     i = pick_branch(m, r);
        const char* t = section(r->shown, branch_shown(r, names[i % NAMES], i >= NAMES), &k);
        struct set  other = t ? covers_of(t, k) : (struct set){ 0 };
        if (t && set_within(&covers, &other))
            next = i;
    }
    int32_t a = (int32_t)roll(REGISTERS), b = (a + 1) % REGISTERS;
    m->plan[m->planned++] = (struct op){ LOOK, o.dev, { target, a } };
    if (o.kind == FORK) {
        m->plan[m->planned++] = (struct op){ FORK, o.dev, { pick_name(m, r), a } };
        return;
    }
    m->plan[m->planned++] = (struct op){ LOOK, o.dev, { next, b } };
    m->plan[m->planned++] = (struct op){ PUBLISH, o.dev, { target, a, b } };
}

/* Close a branch. Another device can have it and not hear of the close, and
 * its work there then comes late. A sweep gives back what nothing needs, or
 * so it seems. */
static void plan_close(struct maker* m, int32_t dev, int32_t branch, int step) {
    int32_t other = (dev + 1 + (int32_t)roll(DEVICES - 1)) % DEVICES, third = DEVICES - dev - other,
            kept = (int32_t)roll(REGISTERS);
    bool    late = roll(3), both = late && roll(3) == 0;
    if (!late && roll(2)) {
        /* Or it gets a save whose contents are gone before it hears of the close. */
        struct op last[] = {
            { SYNC, other, { dev, (int32_t)roll(900) } },
            { SAVE, dev, { branch, (int32_t)roll(m->path_max), 2 * step + 61 } },
            { CLOSE, dev, { branch } },
            { COLLECT, dev, { 0 } },
            { SEND, other, { dev, 0 } },
            { SAVE, other, { branch, (int32_t)roll(m->path_max), 2 * step + 60 } },
        };
        memcpy(m->plan, last, sizeof last);
        m->planned = sizeof last / sizeof *last;
        return;
    }
    if (both)
        m->plan[m->planned++] = (struct op){ SYNC, third, { dev, (int32_t)roll(900) } };
    if (both && roll(2)) /* only one of them follows a file that the sweep gives back */
        m->plan[m->planned++] =
            (struct op){ SAVE, dev, { branch, (int32_t)roll(m->path_max), 2 * step + 59 } };
    if (late)
        m->plan[m->planned++] = (struct op){ SYNC, other, { dev, (int32_t)roll(900) } };
    if (roll(3) == 0) /* it stays open here meanwhile */
        m->plan[m->planned++] = (struct op){ HOLD, dev, { (int32_t)roll(SLOTS), branch } };
    m->plan[m->planned++] = (struct op){ CLOSE, dev, { branch } };
    if (late)
        m->plan[m->planned++] = (struct op){
            SAVE, other, { branch, (int32_t)roll(m->path_max), 2 * step + 60 + (int32_t)roll(2) }
        };
    if (both)
        m->plan[m->planned++] = (struct op){
            SAVE, third, { branch, (int32_t)roll(m->path_max), 2 * step + 60 + (int32_t)roll(2) }
        };
    if (roll(2))
        m->plan[m->planned++] = (struct op){ COLLECT, dev, { 0 } };
    if (late && roll(4)) {
        m->plan[m->planned++] = (struct op){ SYNC, dev, { other, (int32_t)roll(900) } };
        if (both)
            m->plan[m->planned++] = (struct op){ SYNC, dev, { third, (int32_t)roll(900) } };
        m->plan[m->planned++] = (struct op){ LATE, dev, { kept } };
        m->plan[m->planned++] = (struct op){ FORK, dev, { pick_name(m, &replica[dev]), kept } };
    }
}

/* Open a file for writing and save it later. Meanwhile something may happen
 * to it, or to what is on its way, here or on another device. */
static void plan_edit(struct maker* m, const struct replica* r, struct op o, int step) {
    int32_t branch = pick_branch(m, r), slot = (int32_t)roll(SLOTS), dev = o.dev,
            other = (dev + 1 + (int32_t)roll(DEVICES - 1)) % DEVICES,
            path = pick_path(m, r, branch), near = roll(3) ? path : (int32_t)roll(m->path_max);
    if (roll(2)) /* another's save is then at the same time as this one, and either can win */
        m->plan[m->planned++] = (struct op){ SAVE, dev, { branch, path, 2 * step + 58 } };
    m->plan[m->planned++] = (struct op){ HOLD, dev, { slot, branch } };
    m->plan[m->planned++] = (struct op){ o.kind, dev, { slot, path } };
    if (roll(3)) {
        struct op between = { SAVE, roll(2) ? dev : other, { branch, near, 2 * step + 60 } };
        if (roll(3) == 0)
            between = (struct op){
                roll(2) ? REMOVE : MOVE, between.dev, { branch, near, (int32_t)roll(PATHS) }
            };
        m->plan[m->planned++] = between;
        if (between.dev == other)
            m->plan[m->planned++] = (struct op){ SYNC, dev, { other, (int32_t)roll(900) } };
    }
    m->plan[m->planned++] = (struct op){ FINISH, dev, { slot, 2 * step + 62 + (int32_t)roll(2) } };
}

/* A copy from another project, and what happens to its place on the way: to
 * what is there, to the folder around it or to what is in it, here or on
 * another device. It can be undone again. */
static void plan_arrival(struct maker* m, const struct replica* r, struct op o, int step) {
    static const int32_t around[PATHS] = { 0, 1, 2, 6, 6, 7, 3, 5 };
    int32_t              branch = pick_branch(m, r), slot = (int32_t)roll(SLOTS), dev = o.dev,
                         path = roll(2) ? pick_path(m, r, branch) : (int32_t)roll(PATHS),
                         near = roll(2) ? path : around[path], value = 2 * step + 60,
                         who = roll(3) ? dev : (dev + 1 + (int32_t)roll(DEVICES - 1)) % DEVICES;
    struct op*           next = m->plan;
    if (roll(2)) /* there is something, or the folder for it */
        *next++ = (struct op){ SAVE, dev, { branch, roll(2) ? path : around[path], value } };
    *next++ = (struct op){ HOLD, dev, { slot, branch } };
    *next++ = (struct op){ AWAIT, dev, { slot, path } };
    switch (roll(8)) {
        case 0: *next++ = (struct op){ SAVE, who, { branch, near, value + 2 } }; break;
        case 1:
            *next++ = (struct op){ REMOVE, who, { branch, near } };
            if (roll(2))
                *next++ = (struct op){ SAVE, who, { branch, near, value + 2 } };
            break;
        case 2:
        case 3: {
            int32_t away = (int32_t)roll(PATHS);
            *next++ = (struct op){ MOVE, who, { branch, near, away } };
            if (roll(3))
                *next++ = (struct op){ MOVE, who, { branch, away, near } };
            break;
        }
        case 4:
            *next++ =
                plain ? (struct op){ RESTART, who, { 0 } } : (struct op){ CLOSE, who, { branch } };
            break;
        case 5:  *next++ = (struct op){ COLLECT, dev, { 0 } }; break;
        default: break;
    }
    if (who != dev)
        *next++ = (struct op){ SYNC, dev, { who, (int32_t)roll(900) } };
    if (roll(4) == 0)
        *next++ = (struct op){ REFUSE, dev, { (int32_t)roll(1000), (int32_t)roll(3) } };
    *next++ =
        roll(6)
            ? (struct op){ ARRIVE,
                           dev,
                           { slot, roll(3) ? value + 4 + (int32_t)roll(4) : (int32_t)roll(4) } }
            : (struct op){ FORGE, dev, { slot, (int32_t)roll(1000) } };
    m->planned = (int)(next - m->plan);
}

/* The next operation, by the seed and what the devices show. Its text is
 * all that a replay needs. */
static struct op pick(struct maker* m, int step) {
    if (m->planned && roll(3)) {
        struct op first = m->plan[0];
        memmove(&m->plan[0], &m->plan[1], sizeof m->plan - sizeof m->plan[0]);
        m->planned--;
        return first;
    }
    struct op             o = { .dev = (int32_t)roll(DEVICES) };
    const struct replica* r = &replica[o.dev];
    uint32_t              at = roll(m->sum);
    while (at >= m->weight[o.kind])
        at -= m->weight[o.kind++];
    if (o.kind == CLOSE && !m->planned && roll(6)) {
        int32_t branch = pick_branch(m, r);
        for (int tries = 0;
             tries < 8 && branch_shown(r, names[branch % NAMES], branch >= NAMES) == MAIN;
             tries++)
            branch = pick_branch(m, r);
        if (branch_shown(r, names[branch % NAMES], branch >= NAMES) == MAIN)
            o.kind = FORK; /* only Main is here, and it refuses */
        else
            plan_close(m, o.dev, branch, step);
    }
    if ((o.kind == FORK || o.kind == PUBLISH) && !m->planned && roll(6)) {
        plan(m, r, o);
        o.kind = SAVE;
    }
    if ((o.kind == EDIT || o.kind == CREATE) && !m->planned && roll(6)) {
        plan_edit(m, r, o, step);
        o.kind = SAVE;
    }
    if (o.kind == AWAIT && !m->planned && roll(6)) {
        plan_arrival(m, r, o, step);
        o.kind = SAVE;
    }
    if (o.kind == CLOSE && m->planned)
        o.kind = SAVE;
    /* Go on from late work once there is some, also after a sweep. */
    if (!m->planned && m->weight[LATE] && shows_late(r) && roll(3)) {
        int32_t kept = (int32_t)roll(REGISTERS);
        if (roll(2))
            m->plan[m->planned++] = (struct op){ COLLECT, o.dev, { 0 } };
        m->plan[m->planned++] = (struct op){ FORK, o.dev, { pick_name(m, r), kept } };
        return (struct op){ LATE, o.dev, { kept } };
    }
    if (o.kind == LATE && !shows_late(r) && roll(20))
        o.kind = SAVE;
    for (int i = 0; shape[o.kind].args[i]; i++) {
        char type = shape[o.kind].args[i];
        switch (type) {
            case 'b': o.arg[i] = pick_branch(m, r); break;
            case 'n': o.arg[i] = pick_name(m, r); break;
            case 'p':
                o.arg[i] = i == 1 && o.kind != SAVE && o.kind != WRITE && o.kind != CREATE
                             ? pick_path(m, r, o.arg[0])
                             : (int32_t)roll(m->path_max);
                break;
            case 'v': o.arg[i] = 2 * (step + 1) + (int32_t)roll(2); break;
            case 'd': o.arg[i] = (o.dev + 1 + (int32_t)roll(DEVICES - 1)) % DEVICES; break;
            default:  o.arg[i] = (int32_t)roll((uint32_t)limit(type)); break;
        }
    }
    if (o.kind == WRITE && !held[o.dev][o.arg[0]])
        o.arg[0] = 1 - o.arg[0];
    /* A publication reviewed what the branch shows, mostly. */
    if (o.kind == PUBLISH && roll(5)) {
        size_t      size = 0;
        const char* s = section(
            r->shown, branch_shown(r, names[o.arg[0] % NAMES], o.arg[0] >= NAMES), &size);
        struct revision now;
        for (int32_t i = 0; s && revision_of(s, size, &now) && i < REGISTERS; i++)
            if (registers[i].len == now.len && !memcmp(registers[i].bytes, now.bytes, now.len))
                o.arg[1] = i;
    }
    return o;
}

/* ---- a whole scenario ---- */

static void reset(void) {
    for (int i = 0; i <= OTHER; i++) {
        struct replica* r = &replica[i];
        halt(r);
        if (i != OTHER)
            let_go(r);
        free(r->shown);
        struct device* d = r->d;
        *r = (struct replica){ .d = d, .added = -1 };
        d->disk.count = d->disk.durable = d->disk.used = 0;
        d->answer_size = 0;
        d->writes = d->cut = d->refuse = 0;
        d->random = 88172645463325252u + (uint64_t)i;
        d->time = INT64_C(1800000000000000000)
                + (i - 1) * INT64_C(3600000000000); /* clocks an hour apart */
    }
    for (int i = 0; i < fact_count; i++) {
        free(facts[i].revision);
        free(facts[i].text);
    }
    fact_count = save_count = branch_count = lies = 0;
    used_size = 0;
    digest = 0;
    memset(registers, 0, sizeof registers);
    memset(contained, 0, sizeof contained);
}

/* Once everyone agrees, a save that a device showed on a branch is on it.
 * After a close it is one that a closer saw there, or one that is offered
 * as late, or one that somebody took to another branch. A device that lacks
 * the contents of a late save offers the others first, so what each device
 * with these records offers counts. */
static void check_kept(void) {
    const char*     text = replica[0].shown;
    struct set      kept = { 0 }, covers;
    struct revision late;
    bool            whole = true;
    for (int i = 1; i < DEVICES; i++)
        for (int64_t id = 0;
             set_equal(&replica[i].have, &replica[0].have)
             && (id = next_late(replica[i].shown, id, &late, &covers)) != 0;)
            set_join(&kept, &covers);
    for (int64_t id = 0; (id = next_late(text, id, &late, &covers)) != 0;) {
        set_join(&kept, &covers);
        /* Others can come once these have a branch, if they are more than a
         * revision names or more files than a view shows. */
        struct set all = covers;
        for (int i = 0; i < branch_count; i++)
            if (branches[i].id == id)
                set_join(&all, &branches[i].covers);
        whole &= late.len < 80 && births(&all, -1) < files_most;
    }
    for (int i = 0; i < branch_count; i++) {
        size_t      size = 0;
        const char* s = section(text, branches[i].id, &size);
        covers = covers_of(s, size);
        /* With more saves than a revision names it can't say what it has. It
         * can when all agree again, after the next one. */
        struct revision unused;
        whole &= !s || revision_of(s, size, &unused);
        set_join(&kept, &covers);
        set_join(&kept, &branches[i].let_go);
    }
    for (int i = 0; i < branch_count; i++) {
        const struct branch* b = &branches[i];
        size_t               size = 0;
        const char*          s = section(text, b->id, &size);
        struct revision      unused;
        if (!s && !b->closed)
            fail("lost branch: nobody closed branch %lld and it is gone", (long long)b->id);
        if (s && !revision_of(s, size, &unused))
            continue; /* more saves than a revision names, until the next one */
        covers = covers_of(s, size);
        if (s ? !set_within(&b->covers, &covers) : whole && !set_within(&b->covers, &kept))
            fail(
                "lost save: all devices agree, and a save of branch %lld is nowhere:\n%s",
                (long long)b->id,
                text);
    }
}

/* Every late save can be opened whole on some device, to go on from it. */
static void check_late(void) {
    struct set some = { 0 };
    for (int i = 0; i < DEVICES; i++) {
        keep_late(&replica[i]);
        set_join(&some, &replica[i].whole);
    }
    struct revision late;
    struct set      covers;
    for (int from = 0; from < DEVICES; from++)
        for (int64_t id = 0; (id = next_late(replica[from].shown, id, &late, &covers)) != 0;) {
            for (uint32_t at = 8; at < late.len; at += 24) {
                int save = save_find(late.bytes + at);
                if (set_has(&some, save))
                    continue;
                fail(
                    "late work gone: %s is late on branch %lld and no device can open it",
                    save_name(save),
                    (long long)id);
            }
            /* What is offered as one also opens as one. */
            struct command c = { .op = 21, .len = 32 };
            digest_of(&late, c.data);
            for (int i = 0; i < DEVICES; i++) {
                if (!ask(&replica[i], c))
                    fail("fault: a look met a planned cut");
                const struct device* d = replica[i].d;
                if ((status_of(&replica[i]) == 4 && replica[i].room == shared_most)
                    || rows_of(d->answer, d->answer_size) > files_most)
                    fail(
                        "late work too large: device %d offers late saves of branch %lld that no "
                        "branch has room for",
                        i,
                        (long long)id);
            }
        }
}

/* The assignment that an entry's own info names is one author's revision,
 * whole: never some files of one publication with some of another. */
static void check_chosen(struct replica* r) {
    char* text = text_copy(r->shown, strlen(r->shown));
    for (const char* at = text; (at = strstr(at, " GRDNREV2 "));) {
        struct command c = { .op = 21, .len = 32 };
        at += 10;
        for (int i = 0; i < 32; i++) {
            unsigned v;
            if (sscanf(at + 2 * i, "%2x", &v) != 1)
                fail("answer: no digest in %.80s", at);
            c.data[i] = (uint8_t)v;
        }
        /* Main before its first save: only a branch from it has it recorded. */
        uint8_t none[32];
        sha256((const uint8_t*)"GRDNREV2", 8, none);
        if (!ask(r, c))
            fail("fault: a look met a planned cut");
        struct revision v;
        uint8_t         digest_now[32];
        bool            shows = revision_of(r->d->answer, r->d->answer_size, &v);
        if (shows)
            digest_of(&v, digest_now);
        if (shows ? memcmp(digest_now, c.data, 32) != 0
                  : status_of(r) != 1 || (memcmp(c.data, none, 32) && !gave_up(r)))
            fail("not whole: device %d opens %.64s as\n%s", (int)(r - replica), at, r->d->answer);
        if (shows)
            check_contents(r, r->d->answer, r->d->answer_size, NULL, 0, "an entry's own revision");
    }
    free(text);
}

/* Everyone hears everything, and then all agree and nothing is lost. False if
 * a device has no room for all of it. */
static bool agree(uint32_t order) {
    bool blocked[DEVICES];
    for (int round = 0; round < 2; round++)
        for (int i = 0; i < DEVICES; i++) {
            blocked[i] = false;
            for (int j = 0; j < DEVICES; j++)
                if (i != j) {
                    perform(
                        &replica[i],
                        &(struct op){ SYNC, i, { j, (int32_t)(order + (uint32_t)(i + j)) % 900 } });
                    blocked[i] |= replica[i].blocked;
                }
        }
    for (int i = 0; i < DEVICES; i++)
        if (blocked[i]) {
            return false;
        }
    for (int i = 1; i < DEVICES; i++)
        if (!set_equal(&replica[i].have, &replica[0].have))
            fail(
                "missing for good: devices 0 and %d end with different records:\n%s\n%s",
                i,
                replica[0].shown,
                replica[i].shown);
    check_kept();
    check_late();
    /* Only a closed branch loses contents, and every close has arrived. */
    for (int i = 0; i < DEVICES; i++)
        if (strstr(replica[i].shown, " unread "))
            fail("unreadable: device %d has heard every close and shows\n%s", i, replica[i].shown);
    return true;
}

/* Somebody goes on from all late work: a branch from what is offered, until
 * nothing is. Then each save is on a branch or was. */
static void take_late(struct replica* r) {
    const int       d = (int)(r - replica);
    struct revision late, last = { 0 };
    struct set      covers;
    int64_t         id, last_id = 0;
    while ((id = next_late(r->shown, 0, &late, &covers)) != 0) {
        const bool more = id == last_id;
        for (uint32_t at = 8; more && at < last.len; at += 24)
            if (set_has(&covers, save_find(last.bytes + at)) && opens(r, save_find(late.bytes + 8)))
                fail(
                    "older late work: device %d offered %s of branch %lld before what follows it",
                    d,
                    save_name(save_find(last.bytes + at)),
                    (long long)id);
        int name = 0;
        while (name < NAMES && branch_shown(r, names[name], false))
            name++;
        if (name == NAMES || set_size(&r->have) + 2 > journal_most || r->left < 2)
            return;
        struct set had = r->have;
        perform(r, &(struct op){ LATE, d, { 0 } });
        if (more && late.len == 32 && last.len == 32) { /* one save each */
            perform(r, &(struct op){ JOIN, d, { 1, 0 } });
            perform(r, &(struct op){ FORK, d, { name, 1 } });
            if (!set_equal(&had, &r->have))
                fail(
                    "split late work: device %d offered two saves of branch %lld one by one, and "
                    "both fit",
                    d,
                    (long long)id);
        }
        perform(r, &(struct op){ LATE, d, { 1 } });
        perform(r, &(struct op){ FORK, d, { name, 0 } });
        if (set_equal(&had, &r->have))
            return; /* contents given up, or a full catalogue: that answer was checked */
        perform(r, &(struct op){ CLOSE, d, { name } });
        totals->taken_up++;
        last = late;
        last_id = id;
    }
    check_kept();
}

/* Everyone deletes what they can in every branch. With fewer files there is
 * room for what others made, unless a journal is full. */
static bool make_room(uint32_t order) {
    for (int round = 0; round < 3; round++) {
        for (int i = 0; i < DEVICES; i++)
            for (int at = 0; at < 2 * NAMES * PATHS;) {
                int         b = at / PATHS, p = at % PATHS;
                size_t      n = 0;
                int64_t     id = branch_shown(&replica[i], names[b % NAMES], b >= NAMES);
                const char* s = section(replica[i].shown, id, &n);
                struct set  had = replica[i].have;
                if (id && file_at(s, n, paths[p]))
                    perform(&replica[i], &(struct op){ REMOVE, i, { b, p } });
                at += set_equal(&had, &replica[i].have); /* else another can have its name */
            }
        if (agree(order + (uint32_t)round))
            return true;
    }
    for (int i = 0; i < DEVICES; i++) {
        bool named = true; /* a liar can give a branch or a file a name that nobody types here */
        for (int64_t id = 0; named && (id = next_branch(replica[i].shown, id)) != 0;) {
            named = false;
            for (int b = 0; b < 2 * NAMES; b++)
                named |= branch_shown(&replica[i], names[b % NAMES], b >= NAMES) == id;
            size_t       n = 0;
            const char*  s = section(replica[i].shown, id, &n);
            struct entry e;
            for (const char* at = s; named && entry_next(&at, s + n, &e);)
                named = e.parent != 1
                     || (e.name_size == 1 && e.name[0] >= 'a' && e.name[0] <= 'e'); /* paths */
        }
        if (!named || set_size(&replica[i].have) == journal_most || replica[i].left < PATHS)
            return false;
    }
    fail(
        "no room for good: everyone deleted their files, and shows\n%s\n%s\n%s",
        replica[0].shown,
        replica[1].shown,
        replica[2].shown);
}

/* Everyone agrees, restarts, and goes on working. */
static void settle(uint32_t order) {
    agree(order);
    for (int i = 0; i < DEVICES; i++) {
        perform(&replica[i], &(struct op){ RESTART, i, { 0 } });
        check_chosen(&replica[i]);
    }
    for (int b = 0; b < 2 * NAMES; b++) {
        struct replica* r = &replica[b % DEVICES];
        if (branch_shown(r, names[b % NAMES], b >= NAMES))
            perform(r, &(struct op){ SAVE, b % DEVICES, { b, 0, 200 + 2 * b } });
    }
    const bool all = agree(order + 1);
    int        why = 2;
    for (int i = 0; i < DEVICES; i++)
        why = set_size(&replica[i].have) == journal_most ? 0
            : why && replica[i].left < PATHS
                ? 1
                : why;
    totals->short_of[why] += !all;
    const bool made = !all && !plain && make_room(order + 2); /* a deletion gives none there */
    totals->made_room += made;
    if (all || made)
        take_late(&replica[0]);
}

static void prologue(void) {
    for (int i = 0; i < DEVICES; i++) {
        start(&replica[i]);
        if (!show(&replica[i]))
            fail("fault: a look met a planned cut");
    }
}

/* With a maker the scenario is empty, and is made as it runs. */
static bool execute(struct scenario* s, struct maker* m) {
    failure[0] = 0;
    plain = m ? (s->plain = m->plain) : s->plain;
    reset();
    if (setjmp(failed)) {
        for (int i = 0; i <= OTHER; i++)
            halt(&replica[i]);
        return false;
    }
    prologue();
    for (volatile int i = 0; i < (m ? m->count : s->count); i++) {
        if (m)
            s->op[s->count++] = pick(m, i);
        if (talk) {
            char line[128];
            op_text(&s->op[i], line, sizeof line);
            printf("%s\n", line);
        }
        perform(&replica[s->op[i].dev], &s->op[i]);
        totals->ops++;
    }
    if (talk)
        printf("everyone hears everything\n");
    settle((uint32_t)s->count);
    totals->scenarios++;
    totals->digest += digest;
    for (int i = 0; i < DEVICES; i++) {
        totals->boots += (uint64_t)replica[i].boots;
        halt(&replica[i]);
    }
    halt(&replica[OTHER]);
    return true;
}

/* ---- making them smaller ---- */

static bool same_failure(const char* a, const char* b) {
    size_t n = strcspn(a, ":");
    return n == strcspn(b, ":") && !memcmp(a, b, n);
}

/* Drop operations, then shrink what is left, as long as the same check
 * fails. The result is minimal for one step of either. */
static void reduce(struct scenario* s, const char* first) {
    bool again = true;
    while (again) {
        again = false;
        for (int size = s->count / 2 > 0 ? s->count / 2 : 1; size > 0; size /= 2)
            for (int at = 0; at + size <= s->count;) {
                struct scenario t = *s;
                memmove(
                    &t.op[at], &t.op[at + size], (size_t)(t.count - at - size) * sizeof t.op[0]);
                t.count -= size;
                if (execute(&t, NULL) || !same_failure(first, failure)) {
                    at += size;
                    continue;
                }
                *s = t;
                again = true;
            }
        for (int i = 0; i < s->count; i++)
            for (int k = 0; shape[s->op[i].kind].args[k]; k++)
                for (int32_t v = 0; v < s->op[i].arg[k] && v < 24; v++) {
                    struct scenario t = *s;
                    t.op[i].arg[k] = v;
                    if (execute(&t, NULL) || !same_failure(first, failure))
                        continue;
                    *s = t;
                    again = true;
                    break;
                }
    }
}

static void write_scenario(FILE* f, const struct scenario* s) {
    char line[128];
    if (s->plain)
        fprintf(f, "plain\n");
    for (int i = 0; i < s->count; i++) {
        op_text(&s->op[i], line, sizeof line);
        fprintf(f, "%s\n", line);
    }
}

/* A first line "# fails: <check>" says that this one shows a known fault. */
static bool read_scenario(const char* path, struct scenario* out, char known[64]) {
    struct scenario s = { .count = 0 };
    char            line[256];
    FILE*           f = fopen(path, "r");
    if (!f) {
        perror(path);
        return false;
    }
    known[0] = 0;
    while (fgets(line, sizeof line, f)) {
        sscanf(line, "# fails: %63[^\n]", known);
        if (*line == '#' || *line == '\n')
            continue;
        if (!strcmp(line, "plain\n") && !s.count) {
            s.plain = true;
            continue;
        }
        char copy[256];
        strcpy(copy, line);
        if (s.count == OPS_MAX - 1 || !op_parse(copy, &s.op[s.count++])) {
            fprintf(
                stderr,
                "%s: %s: %s",
                path,
                s.count == OPS_MAX - 1 ? "one operation too many" : "not an operation",
                line);
            return false;
        }
        if (s.plain && of_branches(s.op[s.count - 1].kind)) {
            fprintf(stderr, "%s: not without branches: %s", path, line);
            return false;
        }
    }
    fclose(f);
    *out = s;
    return true;
}

static int run(struct scenario s) {
    talk = true;
    if (execute(&s, NULL)) {
        puts("passed");
        return 0;
    }
    printf("FAILED: %s\n", failure);
    return 1;
}

/* ---- every scenario of a family ---- */

/* What one of the processes does: its share of the scenarios. */
struct share {
    const char*     how; /* explore, orders or stops, and the start of a file's name */
    const char*     of;  /* the scenario's name, with a hyphen before it */
    const char*     out;
    uint64_t        first, count;
    struct scenario base;
    int             part, parts;
    uint64_t        at; /* scenarios counted so far, of every part */
    int             bad;
};

/* A scenario has just failed: make it small and keep it. */
static void report(struct share* w, struct scenario s, uint64_t number) {
    char* why = text_copy(failure, strlen(failure));
    int   before = s.count;
    w->bad++;
    reduce(&s, why);
    execute(&s, NULL);
    char path[1024];
    snprintf(
        path,
        sizeof path,
        "%s/%s%s-%s-%llu.txt",
        w->out,
        getprogname(),
        w->of,
        w->how,
        (unsigned long long)number);
    FILE* f = fopen(path, "w");
    if (!f)
        perror(path);
    if (f) {
        fprintf(
            f,
            "# %s %llu, %d operations of %d. %.*s\n",
            w->how,
            (unsigned long long)number,
            s.count,
            before,
            (int)strcspn(failure, "\n"),
            failure);
        write_scenario(f, &s);
        fclose(f);
    }
    printf(
        "%s %llu: %.*s\n  %s\n",
        w->how,
        (unsigned long long)number,
        (int)strcspn(why, "\n"),
        why,
        path);
    fflush(stdout);
    free(why);
}

static void explore_seeds(struct share* w) {
    for (uint64_t seed = w->first + (uint64_t)w->part;
         seed < w->first + w->count && w->bad < BAD_MAX;
         seed += (uint64_t)w->parts)
    {
        struct maker    m = maker_of(seed);
        struct scenario s = { .count = 0 };
        if (!execute(&s, &m))
            report(w, s, seed);
    }
}

/* Every order in which the devices can take their turns. Each device's own
 * operations stay in order. The recursion is as deep as the scenario. */
static void explore_orders(struct share* w, struct scenario* s, const int used[DEVICES]) {
    if (w->bad == BAD_MAX)
        return;
    if (s->count == w->base.count) {
        uint64_t        number = w->at++;
        struct scenario copy = *s;
        if (number % (uint64_t)w->parts == (uint64_t)w->part && !execute(&copy, NULL))
            report(w, *s, number);
        return;
    }
    for (int d = 0; d < DEVICES; d++)
        for (int i = 0, k = 0; i < w->base.count; i++) {
            if (w->base.op[i].dev != d || k++ != used[d])
                continue;
            int next[DEVICES];
            memcpy(next, used, sizeof next);
            next[d]++;
            s->op[s->count++] = w->base.op[i];
            explore_orders(w, s, next);
            s->count--;
        }
}

/* How many orders those are. */
static double orders_of(const struct scenario* s) {
    double n = 1;
    int    turns[DEVICES] = { 0 };
    for (int i = 0; i < s->count; i++)
        n = n * (i + 1) / ++turns[s->op[i].dev];
    return n;
}

/* The power goes, or the store refuses, at every write of every operation.
 * After a cut the drive has none, one or two of the writes that it had not
 * said were durable. */
static void explore_stops(struct share* w) {
    for (int i = 0; i < w->base.count; i++)
        for (int how = 0; how < 6; how++) {
            uint64_t number = w->at++;
            if (number % (uint64_t)w->parts != (uint64_t)w->part)
                continue;
            for (int write = 0, struck = 1; struck && write < 24 && w->bad < BAD_MAX; write++) {
                struct scenario s = w->base;
                memmove(&s.op[i + 1], &s.op[i], (size_t)(s.count++ - i) * sizeof s.op[0]);
                s.op[i] =
                    (struct op){ how < 3 ? CUT : REFUSE, s.op[i].dev, { ADDED + write, how % 3 } };
                stops = 0;
                bool passed = execute(&s, NULL);
                struck = stops != 0;
                if (!passed)
                    report(w, s, number * 100 + (uint64_t)write);
            }
        }
}

static int explore(struct share w) {
    struct timespec a, b;
    memset(totals, 0, sizeof *totals);
    mkdir(w.out, 0777);
    clock_gettime(CLOCK_MONOTONIC, &a);
    fflush(NULL); /* or each process says it again */
    pid_t part[PARTS_MAX];
    for (w.part = 0; w.part < w.parts; w.part++)
        if ((part[w.part] = fork()) == 0) {
            for (int i = 0; i <= OTHER; i++) /* stores of its own */
                replica[i].d = mmap(
                    NULL,
                    sizeof(struct device),
                    PROT_READ | PROT_WRITE,
                    MAP_ANON | MAP_SHARED,
                    -1,
                    0);
            struct scenario s = { .plain = w.base.plain };
            if (!strcmp(w.how, "explore"))
                explore_seeds(&w);
            else if (!strcmp(w.how, "orders"))
                explore_orders(&w, &s, (int[DEVICES]){ 0 });
            else
                explore_stops(&w);
            exit(w.bad != 0);
        }
    int bad = 0;
    for (int i = 0; i < w.parts; i++) {
        int status = 0;
        if (waitpid(part[i], &status, 0) != part[i] || !WIFEXITED(status)) {
            printf("replicas: FAILED: process %d of %s ended with status %x\n", i, w.how, status);
            bad = 1;
        } else
            bad |= WEXITSTATUS(status) != 0;
    }
    clock_gettime(CLOCK_MONOTONIC, &b);
    double seconds = (double)(b.tv_sec - a.tv_sec) + (double)(b.tv_nsec - a.tv_nsec) / 1e9;
    if (totals->short_of[0] + totals->short_of[1] + totals->short_of[2])
        printf(
            "  short of room at the end: %llu for saves, %llu for changes, %llu for files, of "
            "which "
            "%llu made some\n",
            (unsigned long long)totals->short_of[0],
            (unsigned long long)totals->short_of[1],
            (unsigned long long)totals->short_of[2],
            (unsigned long long)totals->made_room);
    printf(
        "  late work taken up at the end: %llu revisions\n", (unsigned long long)totals->taken_up);
    printf(
        "  %s: %llu scenarios passed, %llu operations, %llu deliveries, %llu looks, %llu starts, "
        "%llu power cuts in %.1f s, answers %016llx\n",
        w.how,
        (unsigned long long)totals->scenarios,
        (unsigned long long)totals->ops,
        (unsigned long long)totals->deliveries,
        (unsigned long long)totals->shows,
        (unsigned long long)totals->boots,
        (unsigned long long)totals->cuts,
        seconds,
        (unsigned long long)totals->digest);
    for (int k = 0; k < KINDS && !strcmp(w.how, "explore"); k++) {
        printf("  %-8s", shape[k].word);
        for (int i = 0; i < 20; i++)
            if (totals->answers[k][i])
                printf(" %d:%llu", i, (unsigned long long)totals->answers[k][i]);
        printf("\n");
    }
    return bad;
}

/* Each kept scenario passes in every order of its devices and with a stop at
 * every write. One with a known fault still shows it, until the fix that
 * takes its line out. */
static int check(int count, char** paths, int parts, const char* out) {
    int bad = 0;
    for (int i = 0; i < count; i++) {
        const char*  name = strrchr(paths[i], '/');
        char         known[64], of[64];
        struct share w = { .of = of, .parts = parts, .out = out };
        name = name ? name + 1 : paths[i];
        snprintf(of, sizeof of, "-%.*s", (int)strcspn(name, "."), name);
        if (!read_scenario(paths[i], &w.base, known))
            return 2;
        printf("%s%s%s\n", paths[i], *known ? ", which fails: " : "", known);
        fflush(stdout);
        struct scenario s = w.base;
        bool            passed = execute(&s, NULL);
        if (*known) {
            if (passed || !same_failure(failure, known)) {
                printf(
                    "replicas: FAILED: %s: %s\n",
                    paths[i],
                    passed ? "passes now: take out its line \"# fails:\"" : failure);
                bad = 1;
            }
            continue;
        }
        if (!passed) {
            printf("replicas: FAILED: %s: %s\n", paths[i], failure);
            bad = 1;
            continue;
        }
        w.how = "orders";
        if (orders_of(&w.base) <= ORDERS_MAX)
            bad |= explore(w);
        else
            printf("  orders: %.0f are too many, so only the one given\n", orders_of(&w.base));
        w.how = "stops";
        bad |= explore(w);
    }
    return bad;
}

int main(int argc, char** argv) {
    signal(SIGPIPE, SIG_IGN);
    totals = mmap(NULL, sizeof *totals, PROT_READ | PROT_WRITE, MAP_ANON | MAP_SHARED, -1, 0);
    for (int i = 0; i <= OTHER; i++)
        replica[i].d = mmap(
            NULL, sizeof(struct device), PROT_READ | PROT_WRITE, MAP_ANON | MAP_SHARED, -1, 0);
    const char* how = argc > 1 ? argv[1] : "";
    const char* out = "_build/sim";
    int         parts = (int)sysconf(_SC_NPROCESSORS_ONLN) / 2;
    char        known[64];
    parts = parts < 1 ? 1 : parts > PARTS_MAX ? PARTS_MAX : parts;
    struct share w = { .how = how, .of = "", .parts = parts, .out = out };
    if (argc >= 3 && !strcmp(how, "check"))
        return check(argc - 2, argv + 2, parts, out);
    if (argc == 4 && !strcmp(how, "explore")) {
        w.first = strtoull(argv[2], NULL, 10);
        w.count = strtoull(argv[3], NULL, 10);
        return explore(w);
    }
    if (argc == 3 && (!strcmp(how, "run") || !strcmp(how, "orders") || !strcmp(how, "stops"))) {
        if (!read_scenario(argv[2], &w.base, known))
            return 2;
        return strcmp(how, "run") ? explore(w) : run(w.base);
    }
    fprintf(
        stderr,
        "usage: replicas run|orders|stops <scenario>\n"
        "       replicas explore <first seed> <seeds>\n"
        "       replicas check <scenario>...\n");
    return 2;
}

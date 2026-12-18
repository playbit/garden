/* bedrock/boot.c: see bedrock/boot.h. A slot was written by init, a cell: nothing in
 * it is trusted until every check below has passed, and Bedrock parses nothing
 * of its line but its length and its padding (docs/store.md, "The boot
 * space"). Bounds on the loops of a boot: the end of a root's init
 * restarts the run only from a current that good held another root for
 * when it was chosen, and that current's attempts, counted and committed
 * before anything of it runs, make Bedrock boot it at most
 * SYS_BOOT_ATTEMPTS_MAX times before good, whose end powers off; with no
 * root in good, current is booted whatever its attempts and its init's
 * end powers off; the execve of a slot's Bedrock happens once per life, and
 * the life it starts powers off when its own hash is still not the
 * slot's. */
#include "cell/boot.h"
#include "bedrock/boot.h"
#include "bedrock/program.h"
#include "linux/dhcp.h"

#include "cell/sys.h"
#include "bedrock/cap.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/sha256.h"
#include "bedrock/store.h"
#include "bedrock/bedrock.h"

#define ENV_MAX 64 /* the words Bedrock keeps of its environment; more is refused */

static const char**        env;  /* as the kernel or the last life gave it */
static const char*         self; /* the file this Bedrock was executed from */
static uint8_t             self_hash[SHA256_SIZE];
static uint8_t             slot_buf[SYS_BLOCK_SIZE] __attribute__((aligned(16)));
static struct ostore_block slot_node;
static struct sys_boot_slot
                         selected; /* header of the running root, independent of later slot reads */
static int64_t           root_slot = -1; /* -1: a test run */
static int               root_by_system; /* system= chose it */
static int               root_previous;  /* system=previous asks the installed owner */
static int               root_on_trial;  /* current, and not the root good holds */
static int               root_fallback;  /* on trial, and good holds a root to fall back to */
static const char* const slot_names[SYS_BOOT_SLOTS] = { "current", "good", "trial" };

/* The value of key=<value> in the environment, or NULL (bedrock/main.c's
 * env_value, here for the environment boot_start kept). */
static const char* word(const char* key) {
    for (uint64_t i = 0; i < ENV_MAX && env[i] != NULL; i++) {
        uint64_t k = 0;
        while (key[k] != 0 && env[i][k] == key[k]) {
            k++;
        }
        if (key[k] == 0) {
            return env[i] + k;
        }
    }
    return NULL;
}

static int has_key(const char* e, const char* key) {
    uint64_t k = 0;
    while (key[k] != 0 && e[k] == key[k]) {
        k++;
    }
    return key[k] == 0;
}

/* Linux keeps one value per key. A selection belongs to a position
 * on the line, including when two positions name the same file. */
static const char* numbered(const char* e, const char* name, uint32_t* index) {
    if (!has_key(e, name))
        return NULL;
    while (*name++)
        e++;
    if (*e < '0' || *e > '9')
        return NULL;
    uint32_t n = 0;
    do {
        if (n < SYS_BOOT_BINARIES_MAX + 1)
            n = n * 10 + (uint32_t)(*e - '0');
        e++;
    } while (*e >= '0' && *e <= '9'); /* bounded by the kernel boot word */
    if (index)
        *index = n;
    return *e == '=' ? e + 1 : NULL;
}

static const char* choices[SYS_BOOT_BINARIES_MAX + 1];

void boot_programs_load(uint32_t roots, int with_init) {
    for (uint32_t i = 0; i < ENV_MAX && env[i]; i++) {
        const char* path = numbered(env[i], "prog", NULL);
        if (path && !with_init)
            bedrock_die("boot: a bare launch requires a scoped selection");
        if (path)
            cell_program_load(path);
        uint32_t    index;
        const char* selection = numbered(env[i], "select", &index);
        if (selection) {
            if (index >= roots || choices[index])
                bedrock_die("select: missing or duplicate root");
            choices[index] = selection;
        }
    }
}

void boot_start(const char** envp, const char* path) {
    env = envp;
    self = path;
    if (self == NULL) {
        bedrock_die("boot: no AT_EXECFN: the file Bedrock was executed from is not known");
    }
}

/* The words that say something only about a line of binaries, and the two
 * that say something only without one. cells=, the limit of cells
 * (bedrock/main.c), is of neither kind, and no test's: a restart keeps it. */
static const char* const line_words[] = {
    "first=",    "compositor=", "gateway=", "peer=",        "replicator=", "gpu=",
    "source=",   "home=",       "quic=",    "quic_client=", "gardenap=",   "clipboard=",
    "fs=",       "fsclient=",   "vault=",   "storeowner=",  "llm=",        "fork=",
    "snapshot=", "refuse=",     "discard=", "cellshare=",
};
static const char* const root_words[] = { "system=", "slot=" };

void boot_words_check(int binaries) {
    if (!binaries) {
        for (uint32_t i = 0; i < ENV_MAX && env[i]; i++)
            if (numbered(env[i], "prog", NULL) || numbered(env[i], "select", NULL))
                bedrock_die("boot: cannot add a test program to an installed root");
    }
    const char* const* words = binaries ? root_words : line_words;
    uint64_t           n = binaries ? sizeof root_words / sizeof root_words[0]
                                    : sizeof line_words / sizeof line_words[0];
    for (uint64_t i = 0; i < n; i++) {
        if (word(words[i]) != NULL) {
            print_str(BEDROCK_STDERR, "bedrock: boot: ");
            print_str(BEDROCK_STDERR, words[i]);
            print_str(
                BEDROCK_STDERR,
                binaries
                    ? " chooses a root of the boot space, which a line of binaries never boots\n"
                    : " is a word of a line of binaries, and there is none\n");
            bedrock_die("boot: a word that means nothing on this line");
        }
    }
}

int boot_again(void) {
    const char* w = word("restart=");
    return w != NULL && w[0] == '1' && w[1] == 0;
}

/* 64 lowercase hex digits and a NUL. */
static void hex(const uint8_t h[SHA256_SIZE], char out[2 * SHA256_SIZE + 1]) {
    static const char digits[] = "0123456789abcdef";
    for (uint32_t i = 0; i < SHA256_SIZE; i++) {
        out[2 * i] = digits[h[i] >> 4];
        out[2 * i + 1] = digits[h[i] & 0xf];
    }
    out[2 * SHA256_SIZE] = 0;
}

static void print_hash(const uint8_t h[SHA256_SIZE]) {
    char s[2 * SHA256_SIZE + 1];
    hex(h, s);
    print_str(BEDROCK_STDERR, s);
}

/* The boot space's id: a heap's derivation (bedrock/space.c) with an empty path,
 * the first 16 bytes of the SHA-256 of the salt with its NUL. */
static void boot_id(uint64_t id[2]) {
    static const char salt[] = "garden boot";
    uint8_t           h[SHA256_SIZE];
    sha256(salt, sizeof salt, h);
    memcpy(id, h, 2 * sizeof(uint64_t));
}

int boot_space_is(const uint64_t id[2]) {
    uint64_t b[2];
    boot_id(b);
    return id[0] == b[0] && id[1] == b[1];
}

uint32_t boot_space_index(void) {
    uint64_t id[2];
    boot_id(id);
    int64_t space = store_space_find(id);
    if (space < 0) {
        space = store_space_create(id, SYS_BOOT_SLOTS, 0, STORE_NO_OWNER);
        if (space < 0) {
            bedrock_die("boot: no room in the store for the boot space");
        }
    }
    return (uint32_t)space;
}

/* SHA-256 of the file Bedrock was executed from, into self_hash, read in
 * pieces. Bound: 1,024 pieces of 64 KiB, far above any Bedrock. */
static void hash_self(void) {
    static uint8_t piece[65536];
    int64_t        fd = linux_openat(LINUX_AT_FDCWD, self, LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (fd < 0) {
        bedrock_die("boot: cannot open the file Bedrock was executed from");
    }
    struct sha256 h;
    sha256_init(&h);
    uint32_t turn = 0;
    for (; turn < 1024; turn++) {
        int64_t n = linux_read(fd, piece, sizeof piece);
        if (n == -LINUX_EINTR) {
            continue;
        }
        if (n < 0) {
            bedrock_die("boot: cannot read the file Bedrock was executed from");
        }
        if (n == 0) {
            break;
        }
        sha256_update(&h, piece, (uint64_t)n);
    }
    if (turn == 1024 || linux_close(fd) < 0) {
        bedrock_die(
            "boot: the file Bedrock was executed from is larger than 64 MiB, or will not close");
    }
    sha256_final(&h, self_hash);
}

uint8_t build_grants[7][SHA256_SIZE];

int boot_build_worker(void) {
    const char* value = word("buildworker=");
    return value && value[0] == '1' && value[1] == 0;
}

void boot_build_check(void) {
    if (!boot_build_worker())
        return;
    int64_t fd = linux_openat(LINUX_AT_FDCWD, "/build-grants", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (fd < 0 || linux_read(fd, build_grants, sizeof build_grants) != sizeof build_grants
        || linux_close(fd) < 0)
        bedrock_die("build port: cannot read boot manifest");
    hash_self();
    if (memcmp(self_hash, build_grants[0], SHA256_SIZE))
        bedrock_die("build port: Bedrock differs from boot manifest");
}

/* The root's hash of a slot's three parts (cell/sys.h). */
static void root_hash(const struct sys_boot_slot* s, uint8_t out[SHA256_SIZE]) {
    uint64_t      magic = SYS_ROOT_MAGIC;
    uint32_t      version = SYS_ROOT_VERSION;
    struct sha256 h;
    sha256_init(&h);
    sha256_update(&h, &magic, sizeof magic);
    sha256_update(&h, &version, sizeof version);
    sha256_update(&h, s->bedrock_hash, SHA256_SIZE);
    sha256_update(&h, s->init_hash, SHA256_SIZE);
    sha256_update(&h, &s->line_len, sizeof s->line_len);
    sha256_update(&h, s->line, s->line_len);
    sha256_final(&h, out);
}

static const char slot_empty[] = "empty";
static const char slot_incompatible[] = "its Bedrock cannot open this store format";

/* The static ELF's final 16 bytes advertise the store versions the
 * binary reads, the first and the last (the Makefile's GRDNSV01 trailer):
 * a root whose Bedrock reads no version 7 store, as every one built before it,
 * cannot boot this one. The slot's hash covers the trailer along with the
 * executable. */
static int slot_supports(uint32_t version) {
    _Static_assert(OSTORE_VERSION == 7, "update the Makefile's Bedrock reader trailer");
    const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
    if (s->bedrock_size < 16)
        return 0;
    const uint8_t* trailer = slot_buf + SYS_BOOT_SLOT_BEDROCK + s->bedrock_size - 16;
    uint32_t       first, last;
    memcpy(&first, trailer + 8, sizeof first);
    memcpy(&last, trailer + 12, sizeof last);
    return !memcmp(trailer, "GRDNSV01", 8) && first <= version && version <= last;
}
_Static_assert(
    SYS_BOOT_SLOT_VERSION == 2 && SYS_BOOT_LINE_MAX == 1024,
    "slot_check's refusals say 2 and 1,024");

/* NULL when slot_buf holds a root, slot_empty for a slot never written or
 * emptied, else the check it failed (docs/store.md, "The boot space"). */
static const char* slot_check(void) {
    struct sys_boot_slot s;
    memcpy(&s, slot_buf, sizeof s);
    if (s.magic == 0 && s.state == SYS_BOOT_SLOT_EMPTY) {
        return slot_empty;
    }
    if (s.magic != SYS_BOOT_SLOT_MAGIC) {
        return "its magic is not GRDNSLOT";
    }
    if (s.version != SYS_BOOT_SLOT_VERSION && s.version != SYS_BOOT_SLOT_SOURCE) {
        return "unsupported boot slot version";
    }
    if (s.state == SYS_BOOT_SLOT_EMPTY) {
        return slot_empty;
    }
    if (s.state != SYS_BOOT_SLOT_ROOT) {
        return "its state is neither empty nor a root";
    }
    if (s.bedrock_size == 0 || s.bedrock_size > SYS_BOOT_SLOT_BEDROCK_MAX) {
        return "the Bedrock binary's size is not within its region";
    }
    if (s.init_size == 0 || s.init_size > SYS_BOOT_SLOT_INIT_MAX) {
        return "init's binary's size is not within its region";
    }
    if (s.line_len >= SYS_BOOT_LINE_MAX) {
        return "the line's length is not below 1,024";
    }
    if (s.version == SYS_BOOT_SLOT_SOURCE
        && (s.line_len || !s.program_count || s.program_count > BOOT_PROGRAMS_MAX))
        return "invalid source slot program list";
    for (uint32_t i = 0; s.version == SYS_BOOT_SLOT_VERSION && i < SYS_BOOT_LINE_MAX; i++) {
        if ((s.line[i] == 0) != (i >= s.line_len)) {
            return "the line's bytes do not end in NUL padding at its length";
        }
    }
    uint8_t h[SHA256_SIZE];
    sha256(slot_buf + SYS_BOOT_SLOT_BEDROCK, s.bedrock_size, h);
    if (memcmp(h, s.bedrock_hash, SHA256_SIZE) != 0) {
        return "the Bedrock binary does not hash to its hash";
    }
    sha256(slot_buf + SYS_BOOT_SLOT_INIT, s.init_size, h);
    if (memcmp(h, s.init_hash, SHA256_SIZE) != 0) {
        return "init's binary does not hash to its hash";
    }
    if (s.version == SYS_BOOT_SLOT_SOURCE) {
        boot_binding(&s, h);
        return memcmp(h, s.binding, sizeof h) ? "source slot build binding mismatch" : NULL;
    }
    root_hash(&s, h);
    if (memcmp(h, s.root, SHA256_SIZE) != 0) {
        return "the root's hash is not the hash of its Bedrock, its init and its line";
    }
    return NULL;
}

/* Slot k into slot_buf and checked: NULL for a root, else as slot_check,
 * a refusal said with the slot's name. A block that fails its hash is the
 * store's to report, and no root. */
static const char* slot_load(uint32_t space, uint32_t k) {
    if (store_block_read(space, k, slot_buf, &slot_node) < 0) {
        print_str(BEDROCK_STDERR, "bedrock: boot: slot ");
        print_str(BEDROCK_STDERR, slot_names[k]);
        print_str(BEDROCK_STDERR, " cannot be read: not a root\n");
        return "unreadable";
    }
    const char* why = slot_check();
    if (!why && !slot_supports(OSTORE_VERSION))
        why = slot_incompatible;
    if (why != NULL && why != slot_empty) {
        print_str(BEDROCK_STDERR, "bedrock: boot: slot ");
        print_str(BEDROCK_STDERR, slot_names[k]);
        print_str(BEDROCK_STDERR, " is refused: ");
        print_str(BEDROCK_STDERR, why);
        print_str(BEDROCK_STDERR, "\n");
    }
    return why;
}

static _Noreturn void power_off(const char* why) {
    print_str(BEDROCK_STDERR, "bedrock: boot: ");
    print_str(BEDROCK_STDERR, why);
    print_str(BEDROCK_STDERR, ", powering off\n");
    bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
}

static int digit(char c) {
    return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

static const char* read_hash(const char* w, uint8_t out[SHA256_SIZE], const char* error) {
    for (uint32_t i = 0; i < 2 * SHA256_SIZE; i++) {
        char c = w[i]; /* a NUL before the end fails the digit test and ends the loop */
        int  d = digit(c);
        if (d < 0)
            power_off(error);
        out[i / 2] = (uint8_t)(i % 2 == 0 ? d << 4 : out[i / 2] | d);
    }
    return w + 2 * SHA256_SIZE;
}

static void parse_hash(const char* w, uint8_t out[SHA256_SIZE]) {
    const char* error = "system=: not a hash of 64 lowercase hexadecimal digits";
    if (*read_hash(w, out, error))
        power_off(error);
}

/* tools/selection.py emits kind, direct mask and B for each row. Only
 * children need paths. The root is exactly the Memory already loaded. */
uint32_t boot_selection(uint32_t root, uint32_t memory, uint64_t size) {
    const char* p = choices[root];
    if (!p)
        return 0;
    struct sys_program_row rows[SYS_SELECTION_MAX];
    for (uint32_t i = 0; i < SYS_SELECTION_MAX; i++) {
        bool content = *p == 'b';
        if ((!content && *p != 'p') || digit(*++p) < 0)
            bedrock_die("select: expected kind and direct mask");
        uint64_t mask = 0;
        for (uint32_t j = 0; j < 16 && digit(*p) >= 0; j++)
            mask = (mask << 4) | (uint32_t)digit(*p++);
        if (*p++ != ':')
            bedrock_die("select: invalid mask");
        uint8_t digest[SHA256_SIZE];
        p = read_hash(p, digest, "select: invalid binary digest");
        if (i) {
            char path[SYS_BOOT_PATH_MAX];
            if (*p++ != ':' || *p != '/')
                bedrock_die("select: missing child path");
            uint32_t n = 0;
            while (*p && *p != ',' && n < sizeof path)
                path[n++] = *p++;
            if (n == sizeof path)
                bedrock_die("select: child path too long");
            path[n] = 0;
            memory = cell_image_load(path, &size);
        }
        rows[i].image = program_boot_image(memory, size, digest, content);
        rows[i].direct = mask;
        if (i && object_unheld(memory))
            object_free(memory, NULL); /* reused an earlier image */
        if (!*p)
            return program_boot_select(rows, i + 1);
        if (*p++ != ',')
            bedrock_die("select: invalid row");
    }
    bedrock_die("select: too many entries");
}

/* Packaged roots identify one build. Source roots can name several:
 * use the same trial, good, current preference as init's activate. */
static uint32_t choose_system(uint32_t space, const char* w) {
    uint8_t  want[SHA256_SIZE];
    uint32_t source = SYS_BOOT_SLOTS;
    /* This request must reach the confirmed owner without spending an
     * attempt or running an unconfirmed selection. No build comes from
     * the command line. The owner alone can read its retained choice. */
    if (has_key(w, "previous") && !w[8]) {
        if (slot_load(space, SYS_BOOT_SLOT_GOOD))
            power_off("system=previous: no confirmed system");
        const struct sys_boot_slot* good = (const struct sys_boot_slot*)slot_buf;
        if (good->version != SYS_BOOT_SLOT_SOURCE || memcmp(good->bedrock_hash, self_hash, 32))
            power_off("system=previous: requires a source system on this Bedrock");
        root_previous = 1;
        return SYS_BOOT_SLOT_GOOD;
    }
    parse_hash(w, want);
    for (uint32_t k = 0; k < SYS_BOOT_SLOTS; k++) {
        if (slot_load(space, k) != NULL)
            continue;
        const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
        if (memcmp(s->root, want, sizeof want))
            continue;
        if (s->version == SYS_BOOT_SLOT_VERSION || k == SYS_BOOT_SLOT_TRIAL)
            return k;
        source = k; /* good takes precedence over current */
    }
    if (source < SYS_BOOT_SLOTS && !slot_load(space, source))
        return source;
    print_str(BEDROCK_STDERR, "bedrock: boot: system=");
    print_hash(want);
    print_str(BEDROCK_STDERR, ": no slot holds that root\n");
    power_off("nothing to boot");
}

/* Slot k's attempts, as slot_buf holds them, one more, committed with the
 * flush before anything of the slot runs: 1, or 0 with nothing changed
 * when the store has no room for the write. */
static int count_attempt(uint32_t space, uint32_t k) {
    struct sys_boot_slot* s = (struct sys_boot_slot*)slot_buf;
    if (store_admit(space, k, 1) < 0) {
        return 0;
    }
    struct store_edit* e = store_edit(space, k);
    store_tx_space(space);
    s->attempts++;
    if (store_stage(space, k, slot_buf, &slot_node, NULL, NULL, e) < 0)
        bedrock_die("bug: boot slot write failed after admission");
    store_forget(space, e);
    (void)store_tx_end();
    (void)store_flush();
    return 1;
}

/* Confirmation is for this exact build. One source hash can be staged
 * with two SDKs. A version 2 root already identifies its build. */
static const uint8_t* slot_build(void) {
    const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
    return s->version == SYS_BOOT_SLOT_SOURCE ? s->binding : s->root;
}

static int good_root(uint32_t space, uint8_t out[SHA256_SIZE]) {
    if (slot_load(space, SYS_BOOT_SLOT_GOOD) != NULL) {
        return 0;
    }
    memcpy(out, slot_build(), SHA256_SIZE);
    return 1;
}

/* current, counted while it is on trial, or good once current has had its
 * attempts. The count chooses between the two and nothing else: with no
 * root in good (never declared, or a slot that fails its check) current
 * is all there is, and it is booted with its attempts spent or uncounted,
 * since a root that ran is not refused for want of another. What bounds a
 * failing root then is that its init's end powers off
 * (boot_root_restarts): one boot for each time a person boots. */
static uint32_t choose_current(uint32_t space) {
    uint8_t     good[SHA256_SIZE];
    int         have_good = good_root(space, good);
    const char* why = slot_load(space, SYS_BOOT_SLOT_CURRENT);
    if (why == slot_incompatible && have_good && !slot_load(space, SYS_BOOT_SLOT_GOOD)) {
        print_str(BEDROCK_STDERR, "bedrock: boot: booting the compatible root in good\n");
        return SYS_BOOT_SLOT_GOOD;
    }
    if (why)
        power_off("no root in current to boot");
    const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
    root_on_trial = !have_good || memcmp(slot_build(), good, SHA256_SIZE) != 0;
    root_fallback = root_on_trial && have_good;
    if (!root_on_trial) {
        return SYS_BOOT_SLOT_CURRENT;
    }
    uint32_t attempts = s->attempts;
    if (attempts < SYS_BOOT_ATTEMPTS_MAX && count_attempt(space, SYS_BOOT_SLOT_CURRENT)) {
        return SYS_BOOT_SLOT_CURRENT;
    }
    if (attempts < SYS_BOOT_ATTEMPTS_MAX) {
        /* With a root in good, a boot that cannot be counted is not made:
         * uncounted, a root that fails would be restarted for ever. */
        print_str(
            BEDROCK_STDERR,
            "bedrock: boot: no room in the store to count an attempt of the root in current");
    } else {
        print_str(BEDROCK_STDERR, "bedrock: boot: the root in current was booted ");
        print_u64(BEDROCK_STDERR, attempts);
        print_str(BEDROCK_STDERR, " times and not declared good");
    }
    if (!root_fallback) { /* slot_buf holds current: count_attempt changed nothing */
        print_str(BEDROCK_STDERR, ", and good holds no root: booting current\n");
        return SYS_BOOT_SLOT_CURRENT;
    }
    print_str(BEDROCK_STDERR, ": booting good\n");
    if (slot_load(space, SYS_BOOT_SLOT_GOOD) != NULL) {
        power_off("the root in good is no root now");
    }
    return SYS_BOOT_SLOT_GOOD;
}

/* slot=<k>: the slot an earlier life chose and counted, before it
 * executed the slot's Bedrock. */
static uint32_t choose_again(uint32_t space, const char* w) {
    if (w[0] < '0' || w[0] >= '0' + SYS_BOOT_SLOTS || w[1] != 0) {
        power_off("slot=: not a slot");
    }
    uint32_t k = (uint32_t)(w[0] - '0');
    uint8_t  good[SHA256_SIZE];
    int      have_good = k == SYS_BOOT_SLOT_CURRENT && good_root(space, good);
    if (slot_load(space, k) != NULL) {
        power_off("the slot an earlier life chose is no root now");
    }
    root_on_trial =
        k == SYS_BOOT_SLOT_CURRENT && (!have_good || memcmp(slot_build(), good, SHA256_SIZE) != 0);
    /* As choose_current had it: with a root in good that is another, the
     * life that chose current counted the attempt, or it had chosen good. */
    root_fallback = root_on_trial && have_good;
    return k;
}

static _Noreturn void execute(const char* path, int64_t slot);

/* The slot's Bedrock to the root file system, /bedrock-<hash>, a name no running Bedrock
 * has unless its hash is that, and executed with the slot named. */
static _Noreturn void execute_slot_bedrock(uint32_t k) {
    static char                 path[sizeof "/bedrock-" + 2 * SHA256_SIZE] = "/bedrock-";
    const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
    hex(s->bedrock_hash, path + sizeof "/bedrock-" - 1);
    int64_t fd = linux_openat_create(path, 0700);
    if (fd < 0) {
        power_off("cannot create the slot's Bedrock on the root file system");
    }
    if (write_all(fd, slot_buf + SYS_BOOT_SLOT_BEDROCK, s->bedrock_size) < 0 || linux_close(fd) < 0)
    {
        power_off("cannot write the slot's Bedrock to the root file system");
    }
    execute(path, k);
}

void boot_self(uint64_t hwcap) {
    if (!sha256_supported(hwcap)) {
        bedrock_die("store: this CPU has no SHA-256 instructions (HWCAP_SHA2)");
    }
    hash_self();
    print_str(BEDROCK_STDERR, "bedrock: this is Bedrock ");
    print_hash(self_hash);
    print_str(BEDROCK_STDERR, ", ");
    print_str(BEDROCK_STDERR, self);
    print_str(BEDROCK_STDERR, "\n");
}

void boot_root_say(void) {
    const struct sys_boot_slot* s = &selected;
    print_str(BEDROCK_STDERR, "the root ");
    print_hash(s->root);
    print_str(BEDROCK_STDERR, " in slot ");
    print_str(BEDROCK_STDERR, slot_names[root_slot]);
}

/* The slot booted, its parts and its line. */
static void say_root(void) {
    const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
    print_str(BEDROCK_STDERR, "bedrock: boot: ");
    boot_root_say();
    print_str(BEDROCK_STDERR, root_by_system ? ", chosen by system=" : "");
    if (root_slot == SYS_BOOT_SLOT_CURRENT && !root_by_system && !root_on_trial) {
        print_str(BEDROCK_STDERR, ", declared good");
    } else {
        print_str(BEDROCK_STDERR, ", attempt ");
        print_u64(BEDROCK_STDERR, s->attempts);
    }
    if (root_slot == SYS_BOOT_SLOT_CURRENT && !root_by_system && root_on_trial && !root_fallback) {
        print_str(BEDROCK_STDERR, ", with no root in good to fall back to");
    }
    print_str(BEDROCK_STDERR, "\nbedrock: boot: its Bedrock ");
    print_hash(s->bedrock_hash);
    print_str(BEDROCK_STDERR, ", ");
    print_u64(BEDROCK_STDERR, s->bedrock_size);
    print_str(BEDROCK_STDERR, " bytes; its init ");
    print_hash(s->init_hash);
    print_str(BEDROCK_STDERR, ", ");
    print_u64(BEDROCK_STDERR, s->init_size);
    if (s->version == SYS_BOOT_SLOT_SOURCE) {
        print_str(BEDROCK_STDERR, " bytes\nbedrock: boot: G root code ");
        print_hash(s->programs[0].code);
        print_str(BEDROCK_STDERR, ", binary ");
        print_hash(s->programs[0].binary);
        print_str(BEDROCK_STDERR, "\n");
        return;
    }
    print_str(BEDROCK_STDERR, " bytes\nbedrock: boot: its line: ");
    print_str(BEDROCK_STDERR, s->line);
    print_str(BEDROCK_STDERR, "\n");
}

void boot_root_choose(void) {
    uint32_t    space = boot_space_index();
    const char* again = word("slot=");
    const char* system = word("system=");
    uint32_t    k =
        again != NULL ? choose_again(space, again)
        : system != NULL
            ? choose_system(space, system)
            : choose_current(space);
    root_slot = k;
    memcpy(&selected, slot_buf, sizeof selected);
    root_by_system = system != NULL;
    say_root();
    const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
    if (memcmp(s->bedrock_hash, self_hash, SHA256_SIZE) == 0) {
        return;
    }
    if (again != NULL) {
        print_str(
            BEDROCK_STDERR,
            "bedrock: boot: this Bedrock was executed for the slot, whose Bedrock is another\n");
        power_off("an executed Bedrock that is not the slot's");
    }
    if (boot_build_worker())
        power_off("another Bedrock requires a VM without the build port");
    /* The selected OS may predate deferred DHCP. It can also boot another
     * root in this VM. Leave address acquisition to the initial image. */
    if (word("dhcp="))
        dhcp_request();
    execute_slot_bedrock(k);
}

int64_t boot_root_slot(void) {
    return root_slot;
}

int boot_root_source(void) {
    return selected.version == SYS_BOOT_SLOT_SOURCE;
}

uint32_t boot_root_flags(void) {
    if (root_previous)
        return SYS_BOOT_WORDS_PREVIOUS;
    if (selected.version == SYS_BOOT_SLOT_SOURCE && root_slot == SYS_BOOT_SLOT_CURRENT
        && !root_by_system && root_on_trial)
        return SYS_BOOT_WORDS_PROMOTE;
    return 0;
}

int boot_root_restarts(void) {
    if (root_slot != SYS_BOOT_SLOT_CURRENT || root_by_system || !root_fallback)
        return 0;
    /* A source system may have confirmed this build and finished its work
     * since the slot was chosen. Restart only while it still needs a trial. */
    if (boot_root_source()) {
        uint8_t good[SHA256_SIZE];
        if (good_root(boot_space_index(), good) && !memcmp(selected.binding, good, sizeof good))
            return 0;
    }
    return 1;
}

int boot_root_role(const char* word, uint32_t len) {
    const struct sys_boot_slot* s = &selected;
    if (root_slot < 0 || s->line_len >= SYS_BOOT_LINE_MAX) {
        bedrock_die("bug: a root's line in a test run, or one slot_check let past");
    }
    for (uint32_t i = 0; i + len <= s->line_len; i++) { /* Bound: the line */
        if ((i == 0 || s->line[i - 1] == ' ') && memcmp(s->line + i, word, len) == 0) {
            return 1;
        }
    }
    return 0;
}

uint32_t boot_root_init(uint64_t* size) {
    const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
    if (root_slot < 0) {
        bedrock_die("bug: init from a slot in a test run");
    }
    int64_t object = object_create_memory(
        (s->init_size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1), OBJECT_OWNER_BEDROCK, NULL);
    if (object < 0) {
        bedrock_die("no room for the root's init");
    }
    memcpy(object_at((uint32_t)object)->host, slot_buf + SYS_BOOT_SLOT_INIT, s->init_size);
    *size = s->init_size;
    return (uint32_t)object;
}

/* ---- The execve --------------------------------------------------------- */

/* The words of a test run, which a restart leaves behind so that the next
 * life boots the boot space; system= and slot= with them, since a restart
 * boots current. */
static const char* const test_words[] = {
    "first=",    "compositor=", "gateway=", "peer=",        "replicator=", "gpu=",
    "source=",   "home=",       "quic=",    "quic_client=", "gardenap=",   "clipboard=",
    "fs=",       "fsclient=",   "vault=",   "storeowner=",  "llm=",        "fork=",
    "snapshot=", "input=",      "frames=",  "system=",      "refuse=",     "discard=",
};
#define TEST_WORDS (sizeof test_words / sizeof test_words[0])

/* "key" and the decimal v into out. */
static void put_word(char* out, const char* key, uint64_t v) {
    char     digits[20];
    uint64_t d = sizeof digits;
    uint64_t n = 0;
    do {
        digits[--d] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    while (key[n] != 0) {
        out[n] = key[n];
        n++;
    }
    while (d < sizeof digits) {
        out[n++] = digits[d++];
    }
    out[n] = 0;
}

/* The environment of the next life into out: this one's, less slot= and
 * restart=, and with restart (slot < 0) less the words of a test run;
 * then restart=1; and slot=<k> for an execve of a slot's Bedrock. The wall
 * clock is the kernel's and goes on through the execve. */
static void next_env(const char** out, int64_t slot) {
    static char slot_word[8];
    uint64_t    n = 0;
    uint64_t    i = 0;
    for (; i < ENV_MAX && env[i] != NULL; i++) {
        int drop =
            has_key(env[i], "slot=") || has_key(env[i], "restart=")
            || (slot < 0 && (numbered(env[i], "prog", NULL) || numbered(env[i], "select", NULL)));
        for (uint32_t t = 0; slot < 0 && t < TEST_WORDS; t++) {
            drop |= has_key(env[i], test_words[t]);
        }
        if (!drop) {
            out[n++] = env[i];
        }
    }
    if (i == ENV_MAX && env[i] != NULL) {
        power_off("more than 64 words in the environment to carry");
    }
    out[n++] = "restart=1";
    if (slot >= 0) {
        put_word(slot_word, "slot=", (uint64_t)slot);
        out[n++] = slot_word;
    }
    out[n] = NULL;
}

/* The execve, on the default policy: a thread's policy survives it, and
 * the Display's holder's thread is SCHED_FIFO. */
static _Noreturn void execute(const char* path, int64_t slot) {
    static const char* envp[ENV_MAX + 4];
    const char*        argv[2] = { path, NULL };
    next_env(envp, slot);
    struct linux_sched_param param = { .priority = 0 };
    if (linux_sched_setscheduler(0, LINUX_SCHED_OTHER, &param) < 0) {
        power_off("cannot put the thread that executes on the default policy");
    }
    print_str(BEDROCK_STDERR, "bedrock: executing ");
    print_str(BEDROCK_STDERR, path);
    print_str(BEDROCK_STDERR, "\n");
    int64_t r = linux_execve(path, argv, envp);
    print_str(BEDROCK_STDERR, "bedrock: boot: execve failed: errno ");
    print_u64(BEDROCK_STDERR, (uint64_t)-r);
    print_str(BEDROCK_STDERR, "\n");
    power_off("cannot execute the next Bedrock");
}

_Noreturn void boot_restart(void) {
    execute(self, -1);
}

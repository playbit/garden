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
#include "bedrock/mem.h"
#include "cell/boot.h"
#include "bedrock/boot.h"
#include "bedrock/program.h"
#include "linux/dhcp.h"

#include "cell/sys.h"
#include "bedrock/cap.h"
#include "bedrock/linux.h"
#include "bedrock/host.h"
#include "bedrock/port.h"
#include "bedrock/input.h"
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
static uint32_t            desktop_flags;
static uint8_t             desktop_space[32];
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

static bool exact(const char* value, const char* expected) {
    if (!value)
        return false;
    for (uint32_t i = 0; i < 64; i++) {
        if (value[i] != expected[i])
            return false;
        if (!expected[i])
            return true;
    }
    return false;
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
    return exact(w, "1") || exact(w, "menu");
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

static void foundation_id(uint64_t id[2]) {
    static const char salt[] = "garden foundation";
    uint8_t           h[32];
    sha256(salt, sizeof salt, h);
    memcpy(id, h, 16);
}

int boot_space_is(const uint64_t id[2]) {
    uint64_t b[2];
    if (desktop_flags && !memcmp(id, desktop_space, 16))
        return 1;
    boot_id(b);
    if (id[0] == b[0] && id[1] == b[1])
        return 1;
    foundation_id(b);
    return id[0] == b[0] && id[1] == b[1];
}

uint32_t boot_space_index(void) {
    uint64_t id[2];
    if (desktop_flags)
        memcpy(id, desktop_space, sizeof id);
    else
        boot_id(id);
    int64_t space = store_space_find(id);
    if (space < 0) {
        if (desktop_flags && !word("first="))
            bedrock_die("boot: shared desktop has not been prepared");
        uint32_t blocks = desktop_flags ? 2 * SYS_BOOT_SLOTS : SYS_BOOT_SLOTS;
        space = store_space_create(id, blocks, 0, STORE_NO_OWNER);
        if (space < 0) {
            bedrock_die("boot: no room in the store for the boot space");
        }
    }
    if (desktop_flags) {
        uint64_t blocks, generation, flags;
        store_space_info((uint32_t)space, id, &blocks, &generation, &flags);
        if (blocks != 2 * SYS_BOOT_SLOTS || flags
            || store_space_owner((uint32_t)space) != STORE_NO_OWNER)
            bedrock_die("boot: invalid shared desktop Space");
    }
    return (uint32_t)space;
}

/* The static ELF's final 16 bytes advertise the store versions the
 * binary reads, the first and the last (the Makefile's GRDNSV01 trailer):
 * a root whose Bedrock reads no version 7 store, as every one built before it,
 * cannot boot this one. The slot's hash covers the trailer along with the
 * executable. */
static bool supports_store(const uint8_t* trailer) {
    _Static_assert(OSTORE_VERSION == 7, "update the Makefile's Bedrock reader trailer");
    uint32_t first, last;
    memcpy(&first, trailer + 8, sizeof first);
    memcpy(&last, trailer + 12, sizeof last);
    return !memcmp(trailer, "GRDNSV01", 8) && first <= OSTORE_VERSION && OSTORE_VERSION <= last;
}

/* Allow 1024 reads of 64 KiB plus the EOF probe. An absent
 * or unreadable inactive image cannot disqualify the working one. */
static uint32_t hash_file(int64_t dir, const char* path, uint8_t out[32], bool bedrock) {
    static uint8_t piece[65536];
    int64_t        fd = linux_openat(
        dir, path, LINUX_O_RDONLY | LINUX_O_CLOEXEC | LINUX_O_NOFOLLOW | LINUX_O_NONBLOCK);
    if (fd < 0)
        return 0;
    struct sha256 h;
    sha256_init(&h);
    uint32_t size = 0;
    bool     complete = false;
    for (uint32_t i = 0; i <= 1024; i++) {
        int64_t n = linux_read(fd, piece, sizeof piece);
        if (n == -LINUX_EINTR)
            continue;
        if (n <= 0) {
            complete = n == 0 && size != 0;
            break;
        }
        size += (uint32_t)n;
        if (size >= (64u << 20))
            break;
        sha256_update(&h, piece, (uint64_t)n);
    }
    if (bedrock && complete) {
        uint8_t trailer[16];
        complete = size >= 16 && linux_pread64(fd, trailer, 16, size - 16) == 16
                && supports_store(trailer);
    }
    if (linux_close(fd) < 0 || !complete)
        return 0;
    sha256_final(&h, out);
    return size;
}

static void hash_self(void) {
    if (!hash_file(LINUX_AT_FDCWD, self, self_hash, false))
        bedrock_die("boot: cannot hash the running Bedrock");
}

struct sys_manifest boot_manifest;

int boot_installed(void) {
    return word("cachekey=") != NULL;
}

void boot_manifest_check(void) {
    if (!boot_installed())
        return;
    if (!exact(word("cachekey="), "saved") && !exact(word("cachekey="), "new"))
        bedrock_die("boot: cachekey= expects saved or new");
    int64_t fd = linux_openat(LINUX_AT_FDCWD, "/build-grants", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (fd < 0 || linux_read(fd, &boot_manifest, sizeof boot_manifest) != sizeof boot_manifest
        || linux_close(fd) < 0 || (boot_manifest.flags & ~SYS_MANIFEST_COMPILER))
        bedrock_die("boot: cannot read boot manifest");
    hash_self();
    if (memcmp(self_hash, boot_manifest.bedrock, SHA256_SIZE))
        bedrock_die("boot: Bedrock differs from boot manifest");
}

bool boot_installation_key(uint8_t key[32]) {
    if (exact(word("cachekey="), "new"))
        return host_random(key, 32) == 32;
    return host_store_key(key) || port_read_key(key);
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
static const char slot_foreign[] = "it is not the packaged root that this Garden.app ships";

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
    if (s.version != SYS_BOOT_SLOT_VERSION && !boot_source(&s)) {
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
    if (boot_source(&s))
        return boot_bound(&s) ? NULL : "source slot build binding mismatch";
    root_hash(&s, h);
    if (memcmp(h, s.root, SHA256_SIZE) != 0) {
        return "the root's hash is not the hash of its Bedrock, its init and its line";
    }
    return NULL;
}

/* packaged=, the hash of the one packaged root the Mac's runner ships, or
 * none. The runner adds it when the boot gets a lasting installation key,
 * and Garden.app by itself always does. Such a root carries no approval,
 * and its own line says which binaries become the gateway and the vault,
 * so no other may run (docs/system.md, "Approving a system on one
 * instance"). */
static bool foreign(const struct sys_boot_slot* s) {
    const char* shipped = word("packaged=");
    char        root[2 * SHA256_SIZE + 1];
    hex(s->root, root);
    return shipped && !boot_source(s) && !(has_key(shipped, root) && !shipped[2 * SHA256_SIZE]);
}

static uint32_t slot_block(uint32_t k) {
    return desktop_flags == SYS_BOOT_WORDS_BANK_B ? SYS_BOOT_SLOTS + k : k;
}

/* Slot k into slot_buf and checked: NULL for a root, else as slot_check,
 * a refusal said with the slot's name. A block that fails its hash is the
 * store's to report, and no root. */
static const char* slot_load(uint32_t space, uint32_t k) {
    if (store_block_read(space, slot_block(k), slot_buf, &slot_node) < 0) {
        print_str(BEDROCK_STDERR, "bedrock: boot: slot ");
        print_str(BEDROCK_STDERR, slot_names[k]);
        print_str(BEDROCK_STDERR, " cannot be read: not a root\n");
        return "unreadable";
    }
    const char*                 why = slot_check();
    const struct sys_boot_slot* slot = (const struct sys_boot_slot*)slot_buf;
    if (!why
        && (slot->bedrock_size < 16
            || !supports_store(slot_buf + SYS_BOOT_SLOT_BEDROCK + slot->bedrock_size - 16)))
        why = slot_incompatible;
    if (!why && desktop_flags
        && (!boot_source(slot) || memcmp(slot->bedrock_hash, boot_manifest.bedrock, 32)
            || memcmp(slot->init_hash, boot_manifest.init, 32)))
        why = "wrong shared desktop owner";
    if (!why && foreign(slot))
        why = slot_foreign;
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

int boot_desktop_requested(void) {
    return word("desktop=") != NULL;
}

uint32_t boot_desktop_flags(void) {
    return desktop_flags;
}

/* The trusted packager names the kernel, archive and command in desktop=.
 * Require an identical verified build manifest on both images, including
 * this Bedrock and C init. The immutable header also names the boot Space,
 * so swapping the order cannot silently swap the selections. */
void boot_desktop_open(void* device) {
    struct desktop_header {
        char    magic[8];
        uint8_t grants[32];
        uint8_t images[2][32];
        uint8_t digest[32];
    } h;
    _Static_assert(sizeof h == 136, "host/pi5/shared.py header");
    if (!boot_installed() || word("foundation=") || word("paired=") || word("slot="))
        bedrock_die("boot: shared desktops require a verified installation and owner");
    ostore_host_read(device, 0, slot_buf, 1);
    memcpy(&h, slot_buf, sizeof h);
    uint8_t grants[32], image[32];
    sha256(&boot_manifest, sizeof boot_manifest, grants);
    sha256(&h, sizeof h - sizeof h.digest, desktop_space);
    if (memcmp(h.magic, "GRDNDS01", 8) || memcmp(h.digest, desktop_space, 32)
        || memcmp(h.grants, grants, 32) || !memcmp(h.images[0], h.images[1], 32))
        bedrock_die("boot: incompatible shared desktop header");
    const char* error = "boot: unknown shared desktop";
    if (*read_hash(word("desktop="), image, error))
        power_off(error);
    if (!memcmp(image, h.images[0], 32))
        desktop_flags = SYS_BOOT_WORDS_BANK_A;
    else if (!memcmp(image, h.images[1], 32))
        desktop_flags = SYS_BOOT_WORDS_BANK_B;
    else
        power_off(error);
    print_str(BEDROCK_STDERR, "bedrock: shared desktop ");
    print_hash(image);
    print_str(BEDROCK_STDERR, desktop_flags == SYS_BOOT_WORDS_BANK_A ? " A\n" : " B\n");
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

/* Packaged roots identify one build. A source hash can name several, and
 * then only a build's own hash selects one, as in init's activate. Equal
 * builds start from trial, then good, then current. */
static uint32_t choose_system(uint32_t space, const char* w) {
    uint8_t  want[SHA256_SIZE], build[SHA256_SIZE];
    uint32_t source = SYS_BOOT_SLOTS;
    /* This request must reach the confirmed owner without spending an
     * attempt or running an unconfirmed selection. No build comes from
     * the command line. The owner alone can read its retained choice. */
    if (has_key(w, "previous") && !w[8]) {
        if (slot_load(space, SYS_BOOT_SLOT_GOOD))
            power_off("system=previous: no confirmed system");
        const struct sys_boot_slot* good = (const struct sys_boot_slot*)slot_buf;
        if (!boot_source(good) || memcmp(good->bedrock_hash, self_hash, 32))
            power_off("system=previous: requires a source system on this Bedrock");
        root_previous = 1;
        return SYS_BOOT_SLOT_GOOD;
    }
    parse_hash(w, want);
    for (uint32_t k = 0; k < SYS_BOOT_SLOTS; k++) {
        const char*                 why = slot_load(space, k);
        const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
        if (why == slot_foreign && !memcmp(s->root, want, sizeof want))
            power_off("system=: names a packaged root that is refused"); /* present, so no miss */
        if (why)
            continue;
        bool named = boot_source(s) && !memcmp(s->binding, want, sizeof want);
        if (!named && memcmp(s->root, want, sizeof want))
            continue;
        if (s->version == SYS_BOOT_SLOT_VERSION)
            return k;
        if (source < SYS_BOOT_SLOTS && memcmp(build, s->binding, sizeof build))
            power_off("system=: slots hold two builds of this source. Name one by its build hash");
        memcpy(build, s->binding, sizeof build);
        source = k; /* the slots are in the order current, good, trial */
    }
    if (source < SYS_BOOT_SLOTS && !slot_load(space, source)) {
        const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
        if (memcmp(s->root, want, sizeof want)) {
            print_str(BEDROCK_STDERR, "bedrock: boot: system=");
            print_hash(want);
            print_str(BEDROCK_STDERR, " is a build of ");
            print_hash(s->root);
            print_str(BEDROCK_STDERR, "\n");
        }
        return source;
    }
    print_str(BEDROCK_STDERR, "bedrock: boot: system=");
    print_hash(want);
    print_str(BEDROCK_STDERR, ": no slot holds that root\n");
    power_off("nothing to boot");
}

/* The matching read filled slot_buf and slot_node. Make the new
 * selection durable before any instruction of the trial executes. */
static int save_block(uint32_t space, uint32_t k) {
    if (store_admit(space, k, 1) < 0) {
        return 0;
    }
    struct store_edit* e = store_edit(space, k);
    store_tx_space(space);
    if (store_stage(space, k, slot_buf, &slot_node, NULL, NULL, e) < 0)
        bedrock_die("bug: boot slot write failed after admission");
    store_forget(space, e);
    (void)store_tx_end();
    (void)store_flush();
    return 1;
}

static int count_attempt(uint32_t space, uint32_t k) {
    struct sys_boot_slot* s = (struct sys_boot_slot*)slot_buf;
    s->attempts++;
    if (save_block(space, slot_block(k)))
        return 1;
    s->attempts--;
    return 0;
}

/* A headless development foundation has five private files. Reserve one
 * 64 MiB sparse range per file (hash_file's bound). A single 2 MiB
 * block at index zero selects one of two complete sets. An inactive
 * range is never reused while its descriptor is still published. */
static const char* const members[] = { "bedrock", "cell", "owner", "seed", "system-assets" };
enum {
    MEMBERS = sizeof members / sizeof members[0],
    FILE_BLOCKS = (64 << 20) / SYS_BLOCK_SIZE,
    PAIR_BLOCKS = MEMBERS * FILE_BLOCKS
};

struct foundation {
    uint8_t  digest[32];
    uint32_t size[MEMBERS];
};

struct selection {
    uint8_t           magic[8];
    uint64_t          serial;
    uint64_t          good;
    struct foundation pair[2];
};

_Static_assert(sizeof(struct selection) == 128, "foundation selection on disk");

static const uint8_t    foundation_magic[] = "GRDNAB01";
static uint32_t         foundation_space;
static bool             confirming;
static struct selection running;

/* Include the running kernel version. The installer is responsible for
 * the shared kernel image itself, outside this loader's trust boundary. */
static bool measure_pair(const char* dir, struct foundation* pair) {
    int64_t fd = linux_openat(
        LINUX_AT_FDCWD,
        dir,
        LINUX_O_RDONLY | LINUX_O_CLOEXEC | LINUX_O_NOFOLLOW | 0x4000 /* O_DIRECTORY */);
    if (fd < 0)
        return false;
    uint8_t hashes[MEMBERS + 1][32];
    bool    ok = hash_file(LINUX_AT_FDCWD, "/proc/version", hashes[0], false) != 0;
    for (uint32_t i = 0; ok && i < MEMBERS; i++) {
        pair->size[i] = hash_file(fd, members[i], hashes[i + 1], i == 0);
        ok = pair->size[i] != 0;
    }
    if (linux_close(fd) < 0 || !ok)
        return false;
    sha256(hashes, sizeof hashes, pair->digest);
    return true;
}

static bool read_block(uint32_t k) {
    return store_block_read(foundation_space, k, slot_buf, &slot_node) >= 0;
}

static bool publish(void) {
    if (!read_block(0))
        return false;
    memcpy(slot_buf, &running, sizeof running);
    return save_block(foundation_space, 0);
}

static bool restore_file(int64_t fd, uint32_t first, uint32_t size) {
    if (!size || size > FILE_BLOCKS * SYS_BLOCK_SIZE)
        return false;
    for (uint32_t i = 0; i < FILE_BLOCKS && size > 0; i++) {
        uint32_t n = size > SYS_BLOCK_SIZE ? SYS_BLOCK_SIZE : size;
        if (!read_block(first + i) || write_all(fd, slot_buf, n) < 0)
            return false;
        size -= n;
    }
    return size == 0;
}

/* Reconstruct only the chosen files into an empty initramfs directory.
 * A failed trial readback is overwritten with the confirmed set. */
static bool restore_pair(uint32_t bank, const struct foundation* pair) {
    for (uint32_t i = 0; i < MEMBERS; i++) {
        int64_t fd = linux_openat_create(members[i], 0700);
        if (fd < 0)
            return false;
        bool ok = restore_file(fd, 1 + bank * PAIR_BLOCKS + i * FILE_BLOCKS, pair->size[i]);
        if (linux_close(fd) < 0 || !ok)
            return false;
    }
    struct foundation actual;
    return measure_pair(".", &actual) && !memcmp(&actual, pair, sizeof actual);
}

/* Reserve every changed block before starting. The whole Space fits
 * one group. Leave room for a root write and the next selection even
 * when the payload is incompressible. Unused promises die at exec. */
static bool reserve_pair(uint32_t bank, const struct foundation* pair) {
    if (store_admit(foundation_space, 0, 1) < 0)
        return false;
    for (uint32_t i = 0; i < MEMBERS; i++) {
        uint32_t first = 1 + bank * PAIR_BLOCKS + i * FILE_BLOCKS;
        for (uint32_t k = 0; k < FILE_BLOCKS && k * SYS_BLOCK_SIZE < pair->size[i]; k++)
            if (store_admit(foundation_space, first + k, 1) < 0)
                return false;
    }
    return store_available() >= 2 * (OSTORE_RUN_PAGES + 2);
}

static void stage_reserved(uint32_t index) {
    struct store_edit* e = store_edit(foundation_space, index);
    if (store_stage(foundation_space, index, slot_buf, &slot_node, NULL, NULL, e) < 0)
        power_off("foundation: cannot stage block");
    store_forget(foundation_space, e);
}

static void stage_file(int64_t dir, uint32_t bank, uint32_t i, uint32_t size) {
    int64_t fd = linux_openat(dir, members[i], LINUX_O_RDONLY | LINUX_O_CLOEXEC | LINUX_O_NOFOLLOW);
    if (fd < 0)
        power_off("foundation: missing file");
    uint32_t first = 1 + bank * PAIR_BLOCKS + i * FILE_BLOCKS;
    for (uint32_t k = 0; k < FILE_BLOCKS; k++) {
        if (!size) {
            if (store_tx_discard(foundation_space, first + k) < 0)
                power_off("foundation: cannot discard replaced block");
            continue;
        }
        uint32_t n = size > SYS_BLOCK_SIZE ? SYS_BLOCK_SIZE : size;
        if (!read_block(first + k) || linux_pread64(fd, slot_buf, n, k * SYS_BLOCK_SIZE) != n)
            power_off("foundation: cannot read file");
        memset(slot_buf + n, 0, SYS_BLOCK_SIZE - n);
        stage_reserved(first + k);
        size -= n;
    }
    if (linux_close(fd) < 0 || size)
        power_off("foundation: incomplete file");
}

/* One transaction replaces the descriptor and all its bytes. Read the
 * new root back before the only flush. A fatal exit skips that flush,
 * so the last durable selection still names the complete old bank. */
static bool stage_pair(const char* dir, uint32_t bank, const struct foundation* pair) {
    if (!reserve_pair(bank, pair) || !read_block(0)) {
        print_str(BEDROCK_STDERR, "foundation: cannot reserve entire bank\n");
        return false;
    }
    int64_t base = linux_openat(
        LINUX_AT_FDCWD, dir, LINUX_O_RDONLY | LINUX_O_CLOEXEC | LINUX_O_NOFOLLOW);
    if (base < 0)
        return false;
    running.pair[bank] = *pair;
    memcpy(slot_buf, &running, sizeof running);
    store_tx_space(foundation_space);
    stage_reserved(0);
    for (uint32_t i = 0; i < MEMBERS; i++)
        stage_file(base, bank, i, pair->size[i]);
    (void)store_tx_end();
    if (linux_close(base) < 0 || !restore_pair(bank, pair))
        power_off("foundation: cannot verify staged pair");
    (void)store_flush();
    return true;
}

/* No capability names this private, ownerless Space. A crash during the
 * initial copy leaves an empty descriptor. Only installation can retry. */
static void load_foundation(bool install) {
    uint64_t id[2];
    foundation_id(id);
    int64_t space = store_space_find(id);
    if (space < 0 && install)
        space = store_space_create(id, 1 + 2 * PAIR_BLOCKS, SYS_SPACE_PRIVATE, STORE_NO_OWNER);
    if (space < 0)
        power_off("foundation: no installation");
    foundation_space = (uint32_t)space;
    uint64_t blocks, generation, flags;
    store_space_info(foundation_space, id, &blocks, &generation, &flags);
    if (blocks != 1 + 2 * PAIR_BLOCKS || flags != SYS_SPACE_PRIVATE
        || store_space_owner(foundation_space) != STORE_NO_OWNER || !read_block(0))
        power_off("foundation: invalid selection space");
    memcpy(&running, slot_buf, sizeof running);
    const struct selection blank = { 0 };
    if (install && !memcmp(&running, &blank, sizeof blank)) {
        memcpy(running.magic, foundation_magic, 8);
        struct foundation initial;
        if (!measure_pair("/a", &initial) || !stage_pair("/a", 0, &initial))
            power_off("foundation: cannot install");
    }
    if (memcmp(running.magic, foundation_magic, 8) || running.good > 1)
        power_off("foundation: unknown selection");
}

static void show_pair(const char* label, const uint8_t hash[32]) {
    print_str(BEDROCK_STDERR, "foundation: ");
    print_str(BEDROCK_STDERR, label);
    print_hash(hash);
    print_str(BEDROCK_STDERR, "\n");
}

/* Bind approval to the store, both retained choices, attempt and exact
 * replacement. The ticket is a compare-and-swap value, not a credential.
 * Only the operator can change the trusted kernel command line. */
static bool approved(const char* choice, const uint8_t other[32]) {
    uint64_t identity[2];
    store_identity(identity);
    struct sha256 h;
    uint8_t       ticket[32];
    sha256_init(&h);
    sha256_update(&h, identity, sizeof identity);
    sha256_update(&h, &running, sizeof running);
    sha256_update(&h, other, 32);
    sha256_final(&h, ticket);
    show_pair("candidate ", other);
    show_pair("approval ", ticket);
    char text[65];
    hex(ticket, text);
    return has_key(choice, text) && !choice[64] && running.serial != UINT64_MAX;
}

/* Consume before dispatch. The same command after any reset boots
 * the default. Publish the incoming descriptor only after readback. */
static bool try_pair(const char* choice, uint32_t bank) {
    struct foundation* other = &running.pair[bank];
    struct foundation  incoming = { 0 };
    bool               replace =
        measure_pair("/b", &incoming)
        && memcmp(incoming.digest, running.pair[running.good].digest, 32)
        && memcmp(incoming.digest, other->digest, 32);
    if (other->size[0])
        show_pair(replace ? "replacing " : "retained ", other->digest);
    if ((!replace && !other->size[0])
        || !approved(choice, replace ? incoming.digest : other->digest))
        return false;
    running.serial++;
    if (!publish())
        return false;
    if (!replace)
        return restore_pair(bank, other);
    return stage_pair("/b", bank, &incoming);
}

static _Noreturn void select_pair(const char* choice, const char* disk) {
    /* Linux asm-generic/unistd.h, chdir and chroot. The payload comes
     * only from checked store blocks, never the legacy boot slots. */
    if (linux_call6(49, (intptr_t)"/run", 0, 0, 0, 0, 0) < 0)
        power_off("foundation: missing run directory");
    load_foundation(exact(choice, "install"));
    uint32_t good = (uint32_t)running.good;
    show_pair("default ", running.pair[good].digest);
    bool trial = try_pair(choice, 1 - good);
    if (!trial && !restore_pair(good, &running.pair[good]))
        power_off("foundation: missing confirmed pair");
    show_pair(trial ? "trial " : "boot ", running.pair[trial ? 1 - good : good].digest);
    host_store_close_sd();
    if (linux_call6(51, (intptr_t)".", 0, 0, 0, 0, 0) < 0)
        power_off("foundation: cannot enter pair");
    const char* argv[] = { "/bedrock", "/seed", "/owner", NULL };
    const char* envp[] = { "first=1", trial ? "paired=trial" : "paired=default", disk, NULL };
    linux_execve(argv[0], argv, envp);
    power_off("foundation: cannot execute selected Bedrock");
}

/* Validate the line before opening or formatting any device. */
void boot_foundation_check(uint64_t argc, const char** argv) {
    const char* choice = word("foundation=");
    const char* pair = word("paired=");
    if (!choice && !pair)
        return;
    const char* disk = word("store=");
    if (disk && !exact(disk, "/sd/garden-recovery.store"))
        power_off("foundation: unexpected store");
    if (boot_again() || word("system=") || word("slot=") || boot_installed())
        power_off("foundation: conflicting launch");
    if (choice && !pair && argc == 1)
        return;
    confirming = exact(pair, "trial");
    if (choice || argc != 3 || (!confirming && !exact(pair, "default"))
        || !exact(word("first="), "1") || !exact(self, "/bedrock") || !exact(argv[1], "/seed")
        || !exact(argv[2], "/owner"))
        power_off("foundation: unexpected launch");
}

/* Recheck after execve. No G4 fallback or checkout root can confirm. */
void boot_foundation(void) {
    const char* choice = word("foundation=");
    if (choice)
        select_pair(choice, word("store=") ? "store=/sd/garden-recovery.store" : NULL);
    if (!word("paired="))
        return;
    load_foundation(false);
    struct foundation actual;
    if (!measure_pair("/", &actual)
        || memcmp(&actual, &running.pair[running.good ^ confirming], sizeof actual))
        power_off("foundation: running pair changed");
    show_pair("running ", actual.digest);
}

/* Only a clean exit of the exact trusted owner, after a local build
 * and a useful reply, confirms. A halt or another cell's exit cannot.
 * Its committed work must be durable before changing the default. */
void boot_confirm_foundation(void) {
    if (!confirming)
        return;
    (void)store_flush();
    running.good ^= 1;
    if (!publish())
        power_off("foundation: cannot confirm");
    confirming = false;
    show_pair("confirmed ", running.pair[running.good].digest);
}

/* Confirmation is for this exact build. One source hash can be staged
 * with two SDKs. A version 2 root already identifies its build. */
static const uint8_t* slot_build(void) {
    const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
    return boot_source(s) ? s->binding : s->root;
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
    bool        confirmed = !why && have_good && !memcmp(slot_build(), good, SHA256_SIZE);
    /* Only the initial installed panel can request a menu. With no
     * confirmed match we must offer it before counting a trial or
     * refusing the slot. No workers exist yet, so slot_buf stays put. */
    bool menu = exact(word("restart="), "menu");
    if (port_review && (!boot_again() || menu)) {
        bedrock_unlock();
        bool previous = input_boot_previous(confirmed, menu);
        bedrock_lock();
        if (previous)
            return choose_system(space, "previous");
    }
    if ((why == slot_incompatible || why == slot_foreign) && have_good
        && !slot_load(space, SYS_BOOT_SLOT_GOOD))
    {
        print_str(BEDROCK_STDERR, "bedrock: boot: booting the root in good\n");
        return SYS_BOOT_SLOT_GOOD;
    }
    if (why)
        power_off("no root in current to boot");
    const struct sys_boot_slot* s = (const struct sys_boot_slot*)slot_buf;
    root_on_trial = !confirmed;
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

static _Noreturn void execute(const char* path, int64_t slot, bool menu);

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
    execute(path, k, false);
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
    if (boot_source(s)) {
        print_str(BEDROCK_STDERR, " bytes\nbedrock: boot: G root code ");
        print_hash(s->programs[0].code);
        print_str(BEDROCK_STDERR, ", binary ");
        print_hash(s->programs[0].binary);
        if (desktop_flags) {
            print_str(BEDROCK_STDERR, "\nbedrock: boot: desktop binding ");
            print_hash(s->binding);
        }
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
    root_by_system = system != NULL || root_previous;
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
    if (boot_installed())
        power_off("another Bedrock requires a VM without cachekey=. On a Mac use buildport=0");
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
    return boot_source(&selected);
}

uint32_t boot_root_flags(int installed_panel) {
    if (root_previous)
        return SYS_BOOT_WORDS_PREVIOUS;
    if (root_by_system || !boot_source(&selected) || !root_on_trial)
        return 0;
    uint32_t flags = root_slot == SYS_BOOT_SLOT_CURRENT ? SYS_BOOT_WORDS_PROMOTE : 0;
    if (installed_panel && root_fallback)
        flags |= SYS_BOOT_WORDS_PANEL;
    return flags;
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
 * then restart=1 (menu for a panel gesture); and slot=<k> for an execve of a slot's Bedrock. The
 * wall clock is the kernel's and goes on through the execve. */
static void next_env(const char** out, int64_t slot, bool menu) {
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
    out[n++] = menu ? "restart=menu" : "restart=1";
    if (slot >= 0) {
        put_word(slot_word, "slot=", (uint64_t)slot);
        out[n++] = slot_word;
    }
    out[n] = NULL;
}

/* The execve, on the default policy: a thread's policy survives it, and
 * the Display's holder's thread is SCHED_FIFO. */
static _Noreturn void execute(const char* path, int64_t slot, bool menu) {
    static const char* envp[ENV_MAX + 4];
    const char*        argv[2] = { path, NULL };
    next_env(envp, slot, menu);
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

_Noreturn void boot_restart(bool menu) {
    execute(self, -1, menu);
}

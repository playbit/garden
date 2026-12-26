/* In-memory pins and conditional publication for the structural editor.
 * Only the control reads a graph. The editor reads ordinary G files. */
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#include "lang/edit_merge.h"
#include "lang/graph_in.h"

struct fixture {
    const char* path;
    const char* text; /* NULL means the file is unavailable */
};

static struct edit_group group;
static struct out*       diagnostics;
static char*             arenas[4];

static bool add_file(struct unit* u, const char* path, const char* bytes, uint32_t len) {
    uint32_t    ns = NS_ROOT;
    const char* word = path;
    const char* slash;
    while ((slash = strchr(word, '/'))) {
        ns = tree_ns(u, ns, word, (uint32_t)(slash - word), path);
        if (!ns)
            return false;
        word = slash + 1;
    }
    const char* dot = strchr(word, '.');
    if (dot && !strcmp(dot, ".binary.g"))
        return tree_binary(u, ns, word, (uint32_t)(dot - word), bytes, len, path);
    if (!dot || strcmp(dot, ".g"))
        return false;
    if (!u->has_text && strcmp(path, "prelude.g"))
        ns = tree_ns(u, ns, word, (uint32_t)(dot - word), path);
    uint32_t room;
    char*    dst = tree_room(u, &room);
    if (!ns || !dst || len > room)
        return false;
    memcpy(dst, bytes, len);
    return tree_file(u, ns, path, len) != NULL;
}

static const struct edit_file* change(const struct edit_group* edits, const char* path) {
    for (uint32_t i = 0; edits && i < edits->count; i++) {
        if (!strcmp(edits->files[i].path, path))
            return &edits->files[i];
    }
    return NULL;
}

static void expect_file(const char* path, const char* text) {
    const struct edit_file* e = change(&group, path);
    assert(
        e
        && (text ? e->bytes && e->len == strlen(text) && !memcmp(e->bytes, text, e->len)
                 : !e->bytes));
}

struct inputs {
    const struct fixture*    files;
    const struct edit_group* edits;
};

static int load(struct unit* u, void* context) {
    const struct inputs* in = context;
    for (const struct fixture* f = in->files; f->path; f++) {
        if (!f->text)
            return 0;
        if (!change(in->edits, f->path)
            && !add_file(u, f->path, f->text, (uint32_t)strlen(f->text)))
            return 0;
    }
    for (uint32_t i = 0; in->edits && i < in->edits->count; i++) {
        const struct edit_file* e = &in->edits->files[i];
        assert(change(in->edits, e->path) == e);
        if (e->bytes && !add_file(u, e->path, e->bytes, e->len))
            return 0;
    }
    return 1;
}

static struct checker* parse_files(unsigned slot, struct inputs in, bool text) {
    static struct unit units[4];
    assert(slot < 4);
    size_t size = run_unit_bytes();
    if (!arenas[slot])
        arenas[slot] = malloc(size + sizeof(struct checker));
    assert(arenas[slot]);
    struct unit*    u = &units[slot];
    struct checker* ck = (void*)(arenas[slot] + size);
    run_unit(u, arenas[slot], 1, diagnostics);
    tree_begin(u);
    u->has_text = text;
    if (!load(u, &in) || parse(u) || check_begin(ck, u))
        return NULL;
    return ck;
}

static struct checker* read_files(unsigned slot, struct inputs in) {
    struct checker* ck = parse_files(slot, in, false);
    if (!ck)
        return NULL;
    resolve_all(ck, NULL, NULL);
    return ck->errors ? NULL : ck;
}

static struct edit_snapshot pin(unsigned slot, uint8_t revision, const struct fixture* files) {
    return (struct edit_snapshot){ { revision }, read_files(slot, (struct inputs){ files, NULL }) };
}

static struct checker* overlay(void* context, const struct edit_group* edits) {
    return read_files(3, (struct inputs){ context, edits });
}

/* The only visible write is the switch from one complete collection to the
 * next. Cut power after staging any number of files, including the last. */
static bool publish(
    struct inputs* live,
    const uint8_t  revision[32],
    const uint8_t  other[32],
    const char*    denied,
    uint32_t       cut) {
    if (memcmp(group.revision, revision, 32)
        || memcmp(group.other, other ? other : graph_zero_hash, 32))
        return false;
    for (uint32_t i = 0; i < group.count; i++) {
        if ((denied && !strcmp(group.files[i].path, denied)) || i == cut)
            return false;
    }
    if (cut == group.count)
        return false;
    live->edits = &group;
    return true;
}

static void collect(void* arg, const char* bytes, uint32_t len) {
    char*  text = arg;
    size_t n = strlen(text);
    assert(n + len < OUT_LINE_MAX);
    memcpy(text + n, bytes, len);
    text[n + len] = 0;
}

static void caller_hash(struct graph* g, uint8_t hash[32]) {
    uint8_t root[32];
    assert(!graph_tree(g, "draft", root));
    const uint8_t* value = graph_model_source(g, "x.mine.sub.e");
    assert(value);
    memcpy(hash, value, 32);
}

static void shadow(struct graph* g) {
    const char     nearer[] = "fn a -> int = 9\n";
    struct fixture files[] = {
        { "x.g", "fn a -> int = 1\n" },
        { "x/mine/sub.g", "fn e -> int = a ()\n" },
        { NULL, NULL },
    };
    struct edit_snapshot base = pin(0, 1, files);
    assert(base.ck);
    struct inputs live = { files, NULL };
    uint8_t       before[32], after[32];
    assert(!graph_open(g, "main", "draft"));
    assert(!graph_import(g, "draft", NULL, load, &live));
    caller_hash(g, before);
    assert(!graph_put(g, "draft", "x.mine", nearer, sizeof nearer - 1, NULL));
    caller_hash(g, after);
    assert(!memcmp(before, after, 32));

    assert(edit_add(&base, "x.mine", nearer, overlay, files, &group));
    assert(group.count == 2);
    expect_file("x/mine.g", nearer);
    expect_file("x/mine/sub.g", "fn e -> int = x.a ()\n");
    assert(!publish(&live, (uint8_t[32]){ 2 }, NULL, NULL, UINT32_MAX));
    assert(!publish(&live, base.revision, NULL, files[1].path, UINT32_MAX));
    for (uint32_t cut = 0; cut <= group.count; cut++)
        assert(!publish(&live, base.revision, NULL, NULL, cut));
    assert(!live.edits);
    assert(publish(&live, base.revision, NULL, NULL, UINT32_MAX));
    assert(!graph_import(g, "draft", NULL, load, &live));
    caller_hash(g, after);
    assert(!memcmp(before, after, 32));

    /* A text editor saved only the new file. The caller's bytes are identical. */
    struct fixture       raw[] = { files[0], files[1], { "x/mine.g", nearer }, { NULL, NULL } };
    struct edit_snapshot saved = pin(1, 2, raw);
    char                 diff[OUT_LINE_MAX] = { 0 };
    struct out           sink = { collect, diff };
    assert(saved.ck && edit_diff(&base, &saved, &sink));
    assert(strstr(diff, "x.mine.sub.e") && strstr(diff, "@x.a") && strstr(diff, "@x.mine.a"));
    struct inputs text = { raw, NULL };
    assert(!graph_import(g, "draft", NULL, load, &text));
    caller_hash(g, after);
    assert(memcmp(before, after, 32));
    assert(!graph_abort(g, "draft"));

    files[1].text = NULL;
    struct edit_snapshot incomplete = pin(0, 3, files);
    assert(!incomplete.ck);
    assert(!edit_add(&incomplete, "x.mine", nearer, overlay, files, &group));
}

/* A fresh import of the planned bytes must produce the graph move's
 * complete namespace hash, including comments, order and recursive groups. */
static void compare_move(struct graph* g, struct fixture* files, const char* from, const char* to) {
    struct edit_snapshot base = pin(0, 7, files);
    assert(base.ck && edit_move(&base, from, to, overlay, files, &group));
    struct inputs input = { files, NULL };
    uint8_t       want[32], got[32];
    assert(!graph_open(g, "main", "move"));
    assert(!graph_import(g, "move", NULL, load, &input));
    assert(!graph_move(g, "move", from, to));
    assert(!graph_tree(g, "move", want));
    input.edits = &group;
    assert(!graph_import(g, "move", NULL, load, &input));
    assert(!graph_tree(g, "move", got));
    assert(!memcmp(want, got, 32));
    assert(!graph_abort(g, "move"));
}

static void moves(struct graph* g) {
    struct fixture files[] = {
        { "x.g", "fn a -> int = 1\n" },
        { "x/mine.g",
          "-- Mine\n\n-- a stays in the comment\nfn  e -> int = a ()  -- e\n\nfn last = e ()\n" },
        { "x/mine/sub.g", "fn run = e ()\n" },
        { "app.g", "fn first = x.mine.e ()\nfn local e int -> int = e\n" },
        { "y.g", "fn a -> int = 9\n" },
        { NULL, NULL },
    };
    compare_move(g, files, "x.mine.e", "x.mine.next");
    expect_file(
        "x/mine.g",
        "-- Mine\n\n-- a stays in the comment\nfn  next -> int = a ()  -- e\n\nfn last = "
        "x.mine.next ()\n");
    expect_file("app.g", "fn first = x.mine.next ()\nfn local e int -> int = e\n");
    compare_move(g, files, "x.mine", "y.new");
    expect_file("x/mine.g", NULL);
    expect_file("x/mine/sub.g", NULL);
    expect_file(
        "y/new.g",
        "-- Mine\n\n-- a stays in the comment\nfn  e -> int = x.a ()  -- e\n\nfn last = e ()\n");
    expect_file("y/new/sub.g", "fn run = e ()\n");
    expect_file("app.g", "fn first = y.new.e ()\nfn local e int -> int = e\n");
    struct edit_snapshot base = pin(0, 8, files);
    assert(!edit_move(&base, "x.mine", "x.mine.deep", overlay, files, &group));
    assert(!edit_move(&base, "x.mine", "y", overlay, files, &group));
    assert(!edit_move(&base, "x.mine.e", "x.a", overlay, files, &group));
    assert(!edit_add(&base, "../other", "fn a = 1", overlay, files, &group));
    assert(!group.count);

    struct fixture recursive[] = {
        { "lib.g", "-- Pair\n\n-- left\ntype P = rec n opt link Q\ntype Q = rec n opt link P\n" },
        { "other.g", "type Q = int\n" },
        { NULL, NULL },
    };
    compare_move(g, recursive, "lib.P", "other.Left");
    expect_file("lib.g", "-- Pair\n\ntype Q = rec n opt link other.Left\n");
    expect_file("other.g", "type Q = int\n\n-- left\ntype Left = rec n opt link lib.Q\n");

    struct fixture aliases[] = {
        { "lib/fs.g", "type Shape = enum Circle r int | Dot\n" },
        { "app.g", "fn draw -> lib.fs.Shape = { use lib.fs; fs.Circle { 3 } }\n" },
        { NULL, NULL },
    };
    compare_move(g, aliases, "lib", "tools");
    expect_file("app.g", "fn draw -> tools.fs.Shape = { use @tools.fs; fs.Circle { 3 } }\n");
    compare_move(g, aliases, "lib.fs.Shape", "geo.Kind");
    expect_file("app.g", "fn draw -> geo.Kind = { use lib.fs; geo.Circle { 3 } }\n");

    struct fixture drafts[] = {
        { "lib/fs.g", "fn f = 1\n" },
        { "app.g", "fn e -> int = lib.fs.missing ()\n" },
        { NULL, NULL },
    };
    compare_move(g, drafts, "lib", "tools");
    expect_file("app.g", "fn e -> int = @tools.fs.missing ()\n");

    struct fixture long_name[] = {
        { "lib.g", "type Shape = enum AbcdefghijklmnopqrstuvwxyzABCDEFGH | Dot\nfn keep = 1\n" },
        { "app.g", "fn draw -> lib.Shape = lib.AbcdefghijklmnopqrstuvwxyzABCDEFGH\n" },
        { NULL, NULL },
    };
    compare_move(g, long_name, "lib.Shape", "geo.Kind");
    expect_file("app.g", "fn draw -> geo.Kind = geo.AbcdefghijklmnopqrstuvwxyzABCDEFGH\n");

    struct fixture uses[] = {
        { "lib/fs.g", "fn f = 1\n" },
        { "x.g", "fn e = { use lib.fs; fs.f () }\n" },
        { "other.g", "fn other = { use lib.fs; fs.f () }\n" },
        { NULL, NULL },
    };
    base = pin(0, 10, uses);
    assert(edit_add(&base, "x", "fn lib = 2\n", overlay, uses, &group));
    assert(group.count == 1);
    expect_file("x.g", "fn e = { use @lib.fs; fs.f () }\n\nfn lib = 2\n");
    assert(edit_add(&base, "x.lib.fs", "fn f = 2\n", overlay, uses, &group));
    assert(group.count == 2);
    expect_file("x.g", "fn e = { use @lib.fs; fs.f () }\n");
    assert(edit_move(&base, "x.e", "x.next", overlay, uses, &group));
    assert(group.count == 1);
    expect_file("x.g", "fn next = { use lib.fs; fs.f () }\n");

    uses[1].text = "fn e = { use lib. -- note\n fs; fs.f () }\n";
    base = pin(0, 11, uses);
    assert(edit_add(&base, "elsewhere", "fn g = 2\n", overlay, uses, &group));
    assert(group.count == 1);
    assert(edit_add(&base, "x.lib.fs", "fn f = 2\n", overlay, uses, &group));
    expect_file("x.g", "fn e = { use @lib. -- note\n fs; fs.f () }\n");

    /* A closing backtick can touch the next path. */
    uses[2] = (struct fixture){ "use.g", "fn g = 3\n" };
    uses[1].text = "fn e = { use @`use`lib. -- note\n fs; fs.f () }\n";
    base = pin(0, 12, uses);
    assert(edit_add(&base, "elsewhere", "fn g = 2\n", overlay, uses, &group));
    assert(group.count == 1);
    assert(edit_add(&base, "x.lib.fs", "fn f = 2\n", overlay, uses, &group));
    expect_file("x.g", "fn e = { use @`use`@lib. -- note\n fs; fs.f () }\n");

    struct fixture adjacent[] = {
        { "use.g", "fn g = 3\n" },
        { "lib.g", "fn f = 1\n" },
        { "zlib.g", "fn h = 2\n" },
        { "x.g", "fn e = { use @`use`lib; 1 }\n" },
        { NULL, NULL },
    };
    base = pin(0, 13, adjacent);
    assert(edit_move(&base, "use", "z", overlay, adjacent, &group));
    expect_file("x.g", "fn e = { use @z lib; 1 }\n");

    struct fixture hidden[] = {
        { "x.g", "fn a -> int = 1\n" },
        { "x/sub.g", "fn  e x int -> int = a () + x -- a ()\n" },
        { NULL, NULL },
    };
    base = pin(0, 9, hidden);
    assert(edit_add(&base, "x.sub", "fn a -> int = 9\n", overlay, hidden, &group));
    expect_file("x/sub.g", "fn  e x int -> int = @x.a () + x -- a ()\n\nfn a -> int = 9\n");
}

static void offline(void) {
    struct fixture common[] = {
        { "x.g", "-- Pair\n\nfn  a -> int = 1\n\n-- Right\nfn b -> int = 2\n" }, { NULL, NULL }
    };
    struct fixture left[] = {
        { "x.g", "-- Pair\n\nfn  a -> int = 10\n\n-- Right\nfn b -> int = 2\n" }, { NULL, NULL }
    };
    struct fixture right[] = {
        { "x.g", "-- Pair\n\nfn  a -> int = 1\n\n-- Right\nfn b -> int = 20\n" }, { NULL, NULL }
    };
    const char           merged[] = "-- Pair\n\nfn  a -> int = 10\n\n-- Right\nfn b -> int = 20\n";
    struct edit_snapshot base = pin(0, 1, common), a = pin(1, 2, left), b = pin(2, 3, right);
    struct edit_conflict c;
    assert(edit_merge(&base, &a, &b, NULL, 0, &c, overlay, left, &group) == EDIT_CLEAN);
    expect_file("x.g", merged);
    assert(edit_merge(&base, &b, &a, NULL, 0, &c, overlay, right, &group) == EDIT_CLEAN);
    expect_file("x.g", merged);
    assert(edit_merge(NULL, &a, &b, NULL, 0, &c, overlay, left, &group) == EDIT_INVALID);
    assert(!group.count);

    /* Disagree on a. Keep b's clean edit even when we choose our a.
     * The inputs themselves are the alternatives, including a deletion. */
    right[0].text = "-- Pair\n\nfn  a -> int = 11\n\n-- Right\nfn b -> int = 20\n";
    b = pin(2, 4, right);
    assert(edit_merge(&base, &a, &b, NULL, 0, &c, overlay, left, &group) == EDIT_CONFLICT);
    assert(!group.count && !strcmp(c.name, "x.a") && !c.rebound);
    struct edit_choice pick = { c, false };
    assert(edit_merge(&base, &a, &b, &pick, 1, &c, overlay, left, &group) == EDIT_CLEAN);
    assert(!memcmp(group.revision, a.revision, 32) && !memcmp(group.other, b.revision, 32));
    expect_file("x.g", merged);
    struct inputs live = { left, NULL };
    assert(!publish(&live, (uint8_t[32]){ 5 }, b.revision, NULL, UINT32_MAX));
    assert(!publish(&live, a.revision, (uint8_t[32]){ 5 }, NULL, UINT32_MAX));
    assert(!live.edits && publish(&live, a.revision, b.revision, NULL, UINT32_MAX));

    /* The published resolution descends from 2 and 4. A third device
     * branched at 1. The same choice cannot supersede its unseen 12. */
    struct fixture resolved[] = { { "x.g", merged }, { NULL, NULL } };
    struct fixture late[] = {
        { "x.g", "-- Pair\n\nfn  a -> int = 12\n\n-- Right\nfn b -> int = 2\n" }, { NULL, NULL }
    };
    struct edit_snapshot r = pin(1, 6, resolved), third = pin(2, 5, late);
    assert(edit_merge(&base, &r, &third, &pick, 1, &c, overlay, resolved, &group) == EDIT_INVALID);
    assert(edit_merge(&base, &r, &third, NULL, 0, &c, overlay, resolved, &group) == EDIT_CONFLICT);
    assert(
        !strcmp(c.name, "x.a") && c.revision[1][0] == 6 && c.revision[2][0] == 5 && !group.count);
    /* Keeping our bytes still needs to observe the other head. */
    pick = (struct edit_choice){ c, false };
    assert(edit_merge(&base, &r, &third, &pick, 1, &c, overlay, resolved, &group) == EDIT_CLEAN);
    assert(!group.count);
    live = (struct inputs){ resolved, NULL };
    assert(!publish(&live, r.revision, b.revision, NULL, UINT32_MAX));
    assert(!live.edits && publish(&live, r.revision, third.revision, NULL, UINT32_MAX));
    pick = (struct edit_choice){ c, true };
    assert(edit_merge(&base, &r, &third, &pick, 1, &c, overlay, resolved, &group) == EDIT_CLEAN);
    expect_file("x.g", "-- Pair\n\nfn  a -> int = 12\n\n-- Right\nfn b -> int = 20\n");

    struct fixture removed[] = { { NULL, NULL } };
    b = pin(2, 7, removed);
    a = pin(1, 2, left);
    assert(edit_merge(&base, &a, &b, NULL, 0, &c, overlay, left, &group) == EDIT_CONFLICT);
    assert(!strcmp(c.name, "x.a") && !group.count);
    pick = (struct edit_choice){ c, true };
    assert(edit_merge(&base, &a, &b, &pick, 1, &c, overlay, left, &group) == EDIT_CLEAN);
    expect_file("x.g", NULL);
}

static void rebound(void) {
    struct fixture old[] = { { "x.g", "fn a -> int = 1\n" }, { NULL, NULL } };
    struct fixture caller[] = { old[0], { "x/sub/m.g", "fn e -> int = a ()\n" }, { NULL, NULL } };
    struct fixture nearer[] = { old[0], { "x/sub.g", "fn a -> int = 2\n" }, { NULL, NULL } };
    struct edit_snapshot base = pin(0, 1, old), a = pin(1, 2, caller), b = pin(2, 3, nearer);
    struct edit_conflict c;
    assert(edit_merge(&base, &a, &b, NULL, 0, &c, overlay, caller, &group) == EDIT_CONFLICT);
    assert(c.rebound && !strcmp(c.name, "x.sub.m.e") && !group.count);
    caller[1].text = "fn e -> int = x.a ()\n";
    a = pin(1, 4, caller);
    assert(edit_merge(&base, &a, &b, NULL, 0, &c, overlay, caller, &group) == EDIT_CLEAN);
    assert(group.count == 1);
    expect_file("x/sub.g", nearer[1].text);
}

/* A private text has no project namespace or prelude. Use the compiler
 * as the checker for this fixture, including each candidate and merge. */
static struct checker* read_palette(
    unsigned slot, const char* bytes, const struct edit_group* edits) {
    const struct fixture files[] = { { "Appearance.g", bytes }, { NULL, NULL } };
    struct checker*      ck = parse_files(slot, (struct inputs){ files, edits }, true);
    if (!ck)
        return NULL;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (ck->defs[d].kind != D_CONST)
            return NULL;
        program_add(ck, d);
    }
    if (program_reach(ck, NULL))
        return NULL;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        check_def(ck, d);
        if (ck->errors || ck->defs[d].type != TY_U32)
            return NULL;
    }
    return ck;
}

static struct edit_snapshot palette(unsigned slot, uint8_t revision, const char* bytes) {
    struct checker* ck = read_palette(slot, bytes, NULL);
    assert(ck);
    return (struct edit_snapshot){ { revision }, ck };
}

static struct checker* recheck(void* context, const struct edit_group* edits) {
    return read_palette(3, context, edits);
}

/* These initializers are each one token. Select the written expression,
 * never the definition it refers to or its folded value. */
static struct edit_range initializer(struct edit_snapshot pin, const char* name, uint8_t kind) {
    struct checker* ck = pin.ck;
    uint32_t        d = names_full(ck, name);
    assert(d);
    const struct node* value = &ck->u->nodes[ck->u->nodes[ck->defs[d].node].b];
    assert(value->kind == kind && !value->a);
    const struct tok* t = &ck->u->toks[value->tok];
    return (struct edit_range){ .source = pin, .off = t->off, .len = t->len };
}

/* Keep a branch's bytes after the planner reuses its output buffer. */
static struct edit_snapshot saved(unsigned slot, uint8_t revision, char* bytes, size_t room) {
    const struct edit_file* file = change(&group, "Appearance.g");
    assert(group.count == 1 && file && file->bytes && file->len < room);
    memcpy(bytes, file->bytes, file->len);
    bytes[file->len] = 0;
    return palette(slot, revision, bytes);
}

static void appearance(void) {
    char original[] =
        "-- Palette: 0x2F6FD0\n\nconst  ACCENT u32 = 0x2F6FD0  -- main\n"
        "const HIGHLIGHT u32 = ACCENT\n\n"
        "const WINDOW u32 = 0x1E1E1E\nconst TEXT u32 = 0xF0F0F0";
    char edited[] =
        "-- Palette: 0x2F6FD0\n\nconst  ACCENT u32 = 0x123456  -- main\n"
        "const HIGHLIGHT u32 = ACCENT\n\n"
        "const WINDOW u32 = 0x1E1E1E\nconst TEXT u32 = 0xF0F0F0";
    struct edit_snapshot base = palette(0, 1, original);
    struct edit_range    accent = initializer(base, "ACCENT", N_INT);
    assert(!edit_replace(&base, &accent, "MISSING", recheck, original, &group) && !group.count);
    assert(edit_replace(&base, &accent, "0x123456", recheck, original, &group));
    assert(group.count == 1);
    expect_file("Appearance.g", edited);
    struct edit_snapshot a = palette(1, 2, edited);
    assert(a.ck->defs[names_full(a.ck, "HIGHLIGHT")].value == 0x123456);

    /* The draft survives a stale save. A new comment shifted the literal. */
    struct inputs live = { 0 };
    const char    note[] =
        "-- A long enough note that the old range would still be valid in this comment.\n";
    char shifted[sizeof note + sizeof original];
    strcpy(shifted, note);
    strcat(shifted, original);
    struct edit_snapshot b = palette(0, 3, shifted); /* reuse the checker arena */
    assert(!publish(&live, b.revision, NULL, NULL, UINT32_MAX) && !live.edits);
    expect_file("Appearance.g", edited);
    assert(!edit_replace(&b, &accent, "0x123456", recheck, shifted, &group) && !group.count);
    struct edit_range fresh = initializer(b, "ACCENT", N_INT);
    assert(
        fresh.off != accent.off && edit_replace(&b, &fresh, "0x123456", recheck, shifted, &group));
    assert(publish(&live, b.revision, NULL, NULL, UINT32_MAX));
    strcpy(shifted + strlen(note), edited);
    expect_file("Appearance.g", shifted);

    struct edit_range highlight = initializer(a, "HIGHLIGHT", N_NAME);
    assert(edit_replace(&a, &highlight, "0xabcdef", recheck, edited, &group));
    expect_file(
        "Appearance.g",
        "-- Palette: 0x2F6FD0\n\nconst  ACCENT u32 = 0x123456  -- main\n"
        "const HIGHLIGHT u32 = 0xabcdef\n\n"
        "const WINDOW u32 = 0x1E1E1E\nconst TEXT u32 = 0xF0F0F0");

    base = palette(0, 1, original);
    accent = initializer(base, "ACCENT", N_INT);
    assert(edit_replace(&base, &accent, "0x445566", recheck, original, &group));
    char right[sizeof original];
    b = saved(2, 4, right, sizeof right);
    struct edit_conflict c;
    assert(edit_merge(&base, &a, &b, NULL, 0, &c, recheck, edited, &group) == EDIT_CONFLICT);
    assert(!group.count && !strcmp(c.name, "ACCENT"));

    /* Each author picked the same gray for a different definition. Only
     * Home decides whether to use the resulting pair. */
    struct edit_range text = initializer(base, "TEXT", N_INT);
    struct edit_range window = initializer(base, "WINDOW", N_INT);
    assert(edit_replace(&base, &text, "0x777777", recheck, original, &group));
    char left[sizeof original];
    a = saved(1, 5, left, sizeof left);
    assert(edit_replace(&base, &window, "0x777777", recheck, original, &group));
    b = saved(2, 6, right, sizeof right);
    assert(edit_merge(&base, &a, &b, NULL, 0, &c, recheck, left, &group) == EDIT_CLEAN);
    expect_file(
        "Appearance.g",
        "-- Palette: 0x2F6FD0\n\nconst  ACCENT u32 = 0x2F6FD0  -- main\n"
        "const HIGHLIGHT u32 = ACCENT\n\n"
        "const WINDOW u32 = 0x777777\nconst TEXT u32 = 0x777777");
}

/* A pair of offline edits should give the same bytes in both directions. */
static void placement(const char* before, const char* left, const char* right, const char* result) {
    struct fixture       common[] = { { "m.g", before }, { NULL, NULL } };
    struct fixture       earlier[] = { { "m.g", left }, { NULL, NULL } };
    struct fixture       later[] = { { "m.g", right }, { NULL, NULL } };
    struct edit_snapshot base = pin(0, 1, common), a = pin(1, 2, earlier), b = pin(2, 3, later);
    struct edit_conflict c;
    assert(edit_merge(&base, &a, &b, NULL, 0, &c, overlay, earlier, &group) == EDIT_CLEAN);
    expect_file("m.g", result);
    assert(edit_merge(&base, &b, &a, NULL, 0, &c, overlay, later, &group) == EDIT_CLEAN);
    expect_file("m.g", result);
}

void edit_test(struct graph* g, struct out* err) {
    diagnostics = err;
    shadow(g);
    moves(g);
    offline();
    rebound();
    appearance();
    placement(
        "fn top = 1\n\n-- Section\n\nfn end = 0\n",
        "fn top = 1\n\n-- left\nfn one = 1\n\n-- Section\n\nfn end = 0\n",
        "fn top = 1\n\nfn two = 2\n\n-- Section\n\nfn end = 0\n",
        "fn top = 1\n\n-- left\nfn one = 1\n\nfn two = 2\n\n-- Section\n\nfn end = 0\n");
    placement(
        "fn a = 1\n\n-- End",
        "fn a = 1\n\n-- End\n\nfn b = 2\n",
        "fn a = 1\n\n-- New",
        "fn a = 1\n\nfn b = 2\n-- New");
    placement(
        "fn a = 1;\nfn b = 2\n",
        "fn a = 1; fn b = 2\n",
        "fn a = 1\nfn b = 2\n",
        "fn a = 1\n fn b = 2\n");
    placement("", "fn a = 1 -- note;", "fn b = 2\n", "fn a = 1 -- note;\nfn b = 2\n");
    placement(
        "fn a = 1\nfn b = 2\n",
        "fn a = 1 -- note\nfn b = 2\n",
        "fn a = 1\n-- Section\n\nfn b = 2\n",
        "fn a = 1 -- note\n\n-- Section\n\nfn b = 2\n");
    placement(
        "",
        "fn a = 1 -- first\n-- continued",
        "fn b = 2\n",
        "fn a = 1 -- first\n-- continued\n\nfn b = 2\n");
    placement("", "fn a = 1;", "-- About b\nfn b = 2\n", "fn a = 1;\n-- About b\nfn b = 2\n");
    for (unsigned i = 0; i < 4; i++) {
        free(arenas[i]);
        arenas[i] = NULL;
    }
}

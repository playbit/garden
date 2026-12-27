/* In-memory pins and conditional publication for the structural editor.
 * Only the control reads a graph. The editor reads ordinary G files. */
#include <assert.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include "lang/edit_review.h"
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
    return (struct edit_snapshot){
        .revision = { revision }, .ck = read_files(slot, (struct inputs){ files, NULL })
    };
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
    return (struct edit_snapshot){ .revision = { revision }, .ck = ck };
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

/* ---- a review of two revisions ------------------------------------------- */

struct seen {
    struct edit_item item;
    char             text[4][512];
};
static struct seen seen[32];
static uint32_t    seen_count;
static uint32_t    whole; /* these fixtures have no external files */

static void remember(void* context, const struct edit_item* i) {
    (void)context;
    assert(seen_count < 32);
    struct seen* s = &seen[seen_count++];
    s->item = *i;
    for (uint32_t k = 0; k < 4; k++) {
        assert(i->piece[k].len < sizeof s->text[k]);
        strcpy(s->text[k], i->piece[k].bytes ? "" : "absent");
        if (i->piece[k].bytes) {
            memcpy(s->text[k], i->piece[k].bytes, i->piece[k].len);
            s->text[k][i->piece[k].len] = 0;
        }
    }
}

static const struct seen* item_of(enum edit_kind kind, const char* name) {
    for (uint32_t i = 0; i < seen_count; i++)
        if (seen[i].item.kind == kind && !strcmp(seen[i].item.name, name))
            return &seen[i];
    return NULL;
}

static uint32_t asks(void) {
    uint32_t n = 0;
    for (uint32_t i = 0; i < seen_count; i++)
        n += seen[i].item.kind >= EDIT_KIND_CONFLICT && seen[i].item.kind <= EDIT_KIND_REBOUND;
    return n;
}

static bool plan_review(
    const struct edit_snapshot pins[3],
    struct fixture*            ours,
    const struct edit_pick*    picks,
    uint32_t                   count) {
    seen_count = 0;
    return edit_review(pins, NULL, &whole, picks, count, overlay, ours, remember, NULL, &group);
}

/* A person's candidate, read beside the same three pins. */
static bool check_review(const struct edit_snapshot pins[3], const struct fixture* candidate) {
    struct edit_snapshot c = pin(3, 9, candidate);
    assert(c.ck);
    seen_count = 0;
    bool r = edit_review(pins, c.ck, &whole, NULL, 0, NULL, NULL, remember, NULL, &group);
    assert(!group.count);
    return r;
}

/* Anna and Ben both have the sensor moved. Anna adds a trend, Ben fixes
 * the poll, and they disagree about the scale. */
static void weather(void) {
    struct fixture r100[] = {
        { "weather.g",
          "-- Weather station\n\nfn read -> int = 10\n\nconst SCALE int = 1\n\n"
          "const POLL int = 60\n\nfn display  -> int = read () * SCALE -- shown\n" },
        { NULL, NULL },
    };
    const char*    sensor = "fn read -> int = 10\n";
    struct fixture a3[] = {
        { "weather.g",
          "-- Weather station\n\nconst SCALE int = 2\n\nconst POLL int = 60\n\n"
          "fn display  -> int = sensor.read () * SCALE -- shown\n\nfn trend -> int = 1\n" },
        { "weather/sensor.g", sensor },
        { NULL, NULL },
    };
    struct fixture b2[] = {
        { "weather.g",
          "-- Weather station\n\nconst SCALE int = 3\n\nconst POLL int = 30\n\n"
          "fn display  -> int = sensor.read () * SCALE -- shown\n" },
        { "weather/sensor.g", sensor },
        { NULL, NULL },
    };
    struct edit_snapshot pins[3] = { pin(0, 100, r100), pin(1, 3, a3), pin(2, 2, b2) };
    assert(plan_review(pins, a3, NULL, 0));
    const struct seen* scale = item_of(EDIT_KIND_CONFLICT, "weather.SCALE");
    assert(scale && asks() == 1 && !strcmp(scale->text[0], "const SCALE int = 1"));
    assert(!strcmp(scale->text[1], "const SCALE int = 2"));
    assert(!strcmp(scale->text[2], "const SCALE int = 3"));
    assert(!strcmp(scale->text[3], "const SCALE int = 2"));
    assert(item_of(EDIT_KIND_OURS, "weather.trend"));
    assert(item_of(EDIT_KIND_THEIRS, "weather.POLL"));
    assert(item_of(EDIT_KIND_BOTH, "weather.display"));
    const struct seen* move = item_of(EDIT_KIND_MOVE, "weather.read");
    assert(move && !strcmp(move->text[1], "weather.sensor.read\n"));
    assert(!strcmp(move->text[2], move->text[1]) && !strcmp(move->text[3], move->text[1]));
    /* The common move is already in ours, so only one file changes. */
    const char* ours_scale =
        "-- Weather station\n\nconst SCALE int = 2\n\nconst POLL int = 30\n\n"
        "fn display  -> int = sensor.read () * SCALE -- shown\n\nfn trend -> int = 1\n";
    const char* theirs_scale =
        "-- Weather station\n\nconst SCALE int = 3\n\nconst POLL int = 30\n\n"
        "fn display  -> int = sensor.read () * SCALE -- shown\n\nfn trend -> int = 1\n";
    assert(group.count == 1);
    expect_file("weather.g", ours_scale);
    struct edit_pick pick;
    memcpy(pick.key, scale->item.key, 32);
    uint8_t ours_holds[32];
    memcpy(ours_holds, scale->item.holds, 32);
    assert(plan_review(pins, a3, &pick, 1) && group.count == 1);
    expect_file("weather.g", theirs_scale);
    scale = item_of(EDIT_KIND_CONFLICT, "weather.SCALE");
    assert(scale && !memcmp(scale->item.key, pick.key, 32));
    assert(memcmp(scale->item.holds, ours_holds, 32));

    /* The person writes a third scale. The question is the same one, and a
     * later edit elsewhere leaves what they accepted alone. */
    struct fixture edited[] = {
        { "weather.g",
          "-- Weather station\n\nconst SCALE int = 4\n\n"
          "const POLL int = 30\n\nfn display  -> int = sensor.read () * "
          "SCALE -- shown\n\nfn trend -> int = 1\n" },
        a3[1],
        { NULL, NULL }
    };
    assert(check_review(pins, edited) && asks() == 1);
    scale = item_of(EDIT_KIND_CONFLICT, "weather.SCALE");
    assert(scale && !memcmp(scale->item.key, pick.key, 32));
    assert(!strcmp(scale->text[3], "const SCALE int = 4"));
    uint8_t accepted[32];
    memcpy(accepted, scale->item.holds, 32);
    edited[0].text =
        "-- Weather station\n\nconst SCALE int = 4\n\nconst POLL int = 30\n\n"
        "fn display  -> int = sensor.read () * SCALE\n\nfn trend -> int = 7\n";
    assert(check_review(pins, edited));
    scale = item_of(EDIT_KIND_CONFLICT, "weather.SCALE");
    assert(!memcmp(scale->item.holds, accepted, 32));
    edited[0].text = "const SCALE int = 5\nconst POLL int = 30\n";
    assert(check_review(pins, edited));
    scale = item_of(EDIT_KIND_CONFLICT, "weather.SCALE");
    assert(!memcmp(scale->item.key, pick.key, 32) && memcmp(scale->item.holds, accepted, 32));
    assert(!strcmp(item_of(EDIT_KIND_OURS, "weather.trend")->text[3], "absent"));

    /* A4 is another input. The same question about unchanged alternatives
     * keeps its key, and a changed alternative makes a new one. */
    struct fixture a4[] = { a3[0], a3[1], { NULL, NULL } };
    a4[0].text = "-- Weather station\n\nconst SCALE int = 2\n\nconst POLL int = 60\n\n"
                 "fn display  -> int = sensor.read () * SCALE -- shown\n\nfn trend -> int = 2\n";
    pins[1] = pin(1, 4, a4);
    assert(plan_review(pins, a4, NULL, 0));
    scale = item_of(EDIT_KIND_CONFLICT, "weather.SCALE");
    assert(!memcmp(scale->item.key, pick.key, 32));
    a4[0].text = "const SCALE int = 6\nconst POLL int = 60\n";
    pins[1] = pin(1, 5, a4);
    assert(plan_review(pins, a4, NULL, 0));
    assert(memcmp(item_of(EDIT_KIND_CONFLICT, "weather.SCALE")->item.key, pick.key, 32));
}

/* #815: one name dropped by both and a different destination on each side,
 * with nothing calling it. The merge is clean and the review still asks. */
static void destinations(void) {
    struct fixture old[] = { { "w.g", "fn read -> int = 1\nfn on = 1\n" }, { NULL, NULL } };
    struct fixture a[] = {
        { "w.g", "fn on = 1\n" }, { "w/sensor.g", "fn read -> int = 1\n" }, { NULL, NULL }
    };
    struct fixture b[] = {
        { "w.g", "fn on = 1\n" }, { "w/device.g", "fn read -> int = 2\n" }, { NULL, NULL }
    };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, a), pin(2, 3, b) };
    struct edit_conflict none;
    assert(
        edit_merge(&pins[0], &pins[1], &pins[2], NULL, 0, &none, overlay, a, &group) == EDIT_CLEAN);
    assert(plan_review(pins, a, NULL, 0) && asks() == 1);
    const struct seen* c = item_of(EDIT_KIND_COMPETING, "w.read");
    assert(c && !item_of(EDIT_KIND_MOVE, "w.read"));
    assert(!strcmp(c->text[0], "w.read\n") && !strcmp(c->text[1], "w.sensor.read\n"));
    assert(!strcmp(c->text[2], "w.device.read\n"));
    assert(!strcmp(c->text[3], "w.sensor.read\nw.device.read\n"));
    /* Keeping one of them is what the person accepts. */
    uint8_t key[32], holds[32];
    memcpy(key, c->item.key, 32);
    memcpy(holds, c->item.holds, 32);
    assert(check_review(pins, a));
    c = item_of(EDIT_KIND_COMPETING, "w.read");
    assert(c && !memcmp(key, c->item.key, 32) && memcmp(holds, c->item.holds, 32));
    assert(!strcmp(c->text[3], "w.sensor.read\n"));
    /* A deletion opposite a move is no competing destination. */
    b[1] = (struct fixture){ NULL, NULL };
    pins[2] = pin(2, 4, b);
    assert(plan_review(pins, a, NULL, 0) && !asks());
    assert(!strcmp(item_of(EDIT_KIND_MOVE, "w.read")->text[2], "absent"));
}

/* What the person compares can change with no word of it rewritten, and
 * the answer can be a name that neither side has. */
static void destination_answers(void) {
    struct fixture old[] = {
        { "w.g", "fn read -> int = helper ()\nfn helper -> int = 1\n" },
        { "w/sensor.g", "fn helper -> int = 2\n" },
        { NULL, NULL },
    };
    struct fixture a[] = {
        { "w.g", "fn helper -> int = 1\n" },
        { "w/sensor.g", "fn helper -> int = 2\nfn read -> int = helper ()\n" },
        { NULL, NULL },
    };
    struct fixture a4[] = {
        a[0], { "w/sensor.g", "fn read -> int = helper ()\n" }, { NULL, NULL }
    };
    struct fixture b[] = { a[0], old[1], { "w/device.g", "fn read -> int = 3\n" }, { NULL, NULL } };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, a), pin(2, 3, b) };
    uint8_t              key[32], none[32];
    assert(plan_review(pins, a, NULL, 0));
    memcpy(key, item_of(EDIT_KIND_COMPETING, "w.read")->item.key, 32);
    pins[1] = pin(1, 4, a4);
    assert(plan_review(pins, a4, NULL, 0));
    assert(memcmp(item_of(EDIT_KIND_COMPETING, "w.read")->item.key, key, 32));

    pins[1] = pin(1, 2, a);
    struct fixture dropped[] = { a[0], old[1], { NULL, NULL } };
    struct fixture third[] = {
        a[0], { "w/probe.g", "fn read -> int = 4\n" }, old[1], { NULL, NULL }
    };
    assert(check_review(pins, dropped));
    const struct seen* c = item_of(EDIT_KIND_COMPETING, "w.read");
    assert(!strcmp(c->text[3], "absent"));
    memcpy(none, c->item.holds, 32);
    assert(check_review(pins, third));
    c = item_of(EDIT_KIND_COMPETING, "w.read");
    assert(!strcmp(c->text[3], "w.probe.read\n") && memcmp(c->item.holds, none, 32));
}

/* Three spacings of one text leave a person nothing to choose. */
static void spacing(void) {
    struct fixture       old[] = { { "m.g", "fn a = 1\nfn b = 2\n" }, { NULL, NULL } };
    struct fixture       a[] = { { "m.g", "fn a = 1\n\nfn b = 2\n" }, { NULL, NULL } };
    struct fixture       b[] = { { "m.g", "fn a = 1\n\n\nfn b = 2\n" }, { NULL, NULL } };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, a), pin(2, 3, b) };
    assert(plan_review(pins, a, NULL, 0) && !asks());
}

/* A caller neither side edited binds to the name the other side added.
 * The plan survives for the person to edit. */
static void shadowed(void) {
    struct fixture old[] = { { "x.g", "fn a -> int = 1\n" }, { NULL, NULL } };
    struct fixture caller[] = { old[0], { "x/sub/m.g", "fn e -> int = a ()\n" }, { NULL, NULL } };
    struct fixture nearer[] = { old[0], { "x/sub.g", "fn a -> int = 2\n" }, { NULL, NULL } };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, caller), pin(2, 3, nearer) };
    assert(plan_review(pins, caller, NULL, 0) && asks() == 1);
    assert(item_of(EDIT_KIND_REBOUND, "x.sub.m.e") && group.count == 1);
    expect_file("x/sub.g", nearer[1].text);
    struct fixture fixed[] = { old[0], caller[1], nearer[1], { NULL, NULL } };
    /* The question is about the caller, whichever sides are compared. */
    uint8_t key[32];
    memcpy(key, item_of(EDIT_KIND_REBOUND, "x.sub.m.e")->item.key, 32);
    struct edit_snapshot turned[3] = { pins[0], pins[2], pins[1] };
    assert(check_review(turned, fixed) && asks() == 1);
    assert(!memcmp(item_of(EDIT_KIND_REBOUND, "x.sub.m.e")->item.key, key, 32));
    fixed[1].text = "fn  e -> int = a () -- the nearer one\n";
    assert(check_review(pins, fixed));
    assert(item_of(EDIT_KIND_REBOUND, "x.sub.m.e")); /* layout settles nothing */
    fixed[1].text = "fn e -> int = x.a ()\n";
    assert(check_review(pins, fixed) && !asks());
}

/* The sides differ in layout and in meaning. The plan has our spacing and
 * their nearer name, which is neither side's definition. */
static void respaced(void) {
    struct fixture old[] = {
        { "w.g", "fn read -> int = 1\n" },
        { "w/a.g", "fn show -> int = read ()\n" },
        { NULL, NULL },
    };
    struct fixture a[] = { old[0], { "w/a.g", "fn show  -> int = read ()\n" }, { NULL, NULL } };
    struct fixture b[] = {
        old[0], { "w/a.g", "fn read -> int = 2\n\nfn show -> int = read ()\n" }, { NULL, NULL }
    };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, a), pin(2, 3, b) };
    assert(plan_review(pins, a, NULL, 0) && asks() == 2);
    assert(item_of(EDIT_KIND_CONFLICT, "w.a.show") && item_of(EDIT_KIND_REBOUND, "w.a.show"));
    assert(check_review(pins, a) && asks() == 1);
    assert(check_review(pins, b) && asks() == 1);
}

/* Theirs still calls what ours deleted. A missing name is a draft's, so
 * the plan is there to edit, and its new caller is asked about. */
static void deleted(void) {
    struct fixture old[] = { { "x.g", "fn a -> int = 1\nfn b = 1\n" }, { NULL, NULL } };
    struct fixture gone[] = { { "x.g", "fn b = 1\n" }, { NULL, NULL } };
    struct fixture uses[] = {
        { "x.g", "fn a -> int = 1\nfn b = 1\nfn c -> int = a ()\n" }, { NULL, NULL }
    };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, gone), pin(2, 3, uses) };
    assert(plan_review(pins, gone, NULL, 0) && asks() == 1 && group.count == 1);
    assert(item_of(EDIT_KIND_THEIRS, "x.c") && item_of(EDIT_KIND_REBOUND, "x.c"));
    expect_file("x.g", "fn b = 1\nfn c -> int = a ()\n");
}

/* Only a person wrote the caller, so no side can say what it meant. A
 * second answer to its name asks, whatever was lost about its history. */
static void own_caller(void) {
    struct fixture old[] = {
        { "w.g", "fn trend -> int = 1\n" }, { "w/s.g", "fn read -> int = 2\n" }, { NULL, NULL }
    };
    struct fixture ours[] = {
        old[0], { "w/s.g", "fn read -> int = 2\nfn trend -> int = 3\n" }, { NULL, NULL }
    };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, ours), pin(2, 3, old) };
    struct fixture       own[] = {
        old[0], ours[1], { "w/s/deep.g", "fn show -> int = trend ()\n" }, { NULL, NULL }
    };
    assert(check_review(pins, own) && asks() == 1);
    const struct seen* c = item_of(EDIT_KIND_REBOUND, "w.s.deep.show");
    assert(c && !strcmp(c->text[1], "absent"));
    uint8_t key[32], holds[32];
    memcpy(key, c->item.key, 32);
    memcpy(holds, c->item.holds, 32);
    /* The next comparison asks the same question. */
    struct edit_snapshot joined[3] = { pins[0], pins[2], pins[1] };
    assert(check_review(joined, own) && asks() == 1);
    c = item_of(EDIT_KIND_REBOUND, "w.s.deep.show");
    assert(!memcmp(c->item.key, key, 32) && !memcmp(c->item.holds, holds, 32));
    /* The target dropped the one it could have meant. */
    struct fixture dropped[] = { ours[1], { NULL, NULL } };
    struct fixture left[] = { ours[1], own[2], { NULL, NULL } };
    pins[1] = pin(1, 4, dropped);
    assert(check_review(pins, left) && item_of(EDIT_KIND_REBOUND, "w.s.deep.show"));
    pins[1] = pin(1, 2, ours);
    /* A part of a name and a local have no second answer, and neither does
     * a full name. */
    own[2].text = "fn show -> int = s.trend ()\nfn local trend int -> int = trend\n";
    assert(check_review(pins, own) && !asks());
    own[2].text = "fn show -> int = w.trend ()\n";
    assert(check_review(pins, own) && !asks());
    own[2].text = "fn show -> int = read ()\n";
    assert(check_review(pins, own) && !asks());
    own[2].text = "fn show -> int = @w.s.trend () + @w.trend ()\n";
    assert(check_review(pins, own) && !asks());
    /* Both were there all along. */
    struct edit_snapshot same[3] = { pins[1], pins[1], pins[1] };
    own[2].text = "fn show -> int = trend ()\n";
    assert(check_review(same, own) && !asks());
}

/* The same question where the name goes through a use, is a constructor or
 * a builtin, and where a constant now stands before what was a namespace. */
static void own_names(void) {
    static const struct {
        const char *added, *text;
        uint32_t    asks;
    } c[] = {
        { "fn other -> int = 1\n", "fn show -> int = { use lib.m; m.sum () }\n", 0 },
        { "fn other -> int = 1\n", "fn show = print (monotime ())\n", 0 },
        { "fn sum -> int = 2\n", "fn show -> int = { use lib.m; m.sum () }\n", 1 },
        { "fn sum -> int = 2\n", "fn show -> int = { use lib lib.m; m.sum () }\n", 1 },
        { "fn sum -> int = 2\n", "fn show -> int = { use @lib.m; m.sum () }\n", 0 },
        { "fn sum -> int = 2\n", "fn show -> int = lib.m.sum ()\n", 1 },
        { "fn sum -> int = 2\n", "fn show -> int = @lib.m.sum ()\n", 0 },
    };
    struct fixture old[] = {
        { "lib/m.g", "fn sum -> int = 1\n" },
        { "w.g", "type Tone = enum Red | Blue\n" },
        { NULL, NULL }
    };
    for (uint32_t i = 0; i < sizeof c / sizeof c[0]; i++) {
        struct fixture ours[] = { old[0], old[1], { "w/lib/m.g", c[i].added }, { NULL, NULL } };
        struct fixture own[] = { old[0], old[1], ours[2], { "w/x.g", c[i].text }, { NULL, NULL } };
        struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, ours), pin(2, 3, old) };
        assert(check_review(pins, own) && asks() == c[i].asks);
        assert(!c[i].asks || item_of(EDIT_KIND_REBOUND, "w.x.show"));
    }
    static const struct {
        const char *path, *added, *text;
    } n[] = {
        { "w/s.g", "type Alarm = enum Red | Off\n", "fn show -> Tone = Red\n" },
        { "w/s.g", "fn monotime -> int = 1\n", "fn show = print (monotime ())\n" },
        { "w/s.g", "type Lib = rec m int\nconst lib int = 1\n", "fn show -> int = lib.m.sum ()\n" },
    };
    for (uint32_t i = 0; i < sizeof n / sizeof n[0]; i++) {
        struct fixture ours[] = { old[0], old[1], { n[i].path, n[i].added }, { NULL, NULL } };
        struct fixture own[] = {
            old[0], old[1], ours[2], { "w/s/x.g", n[i].text }, { NULL, NULL }
        };
        struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, ours), pin(2, 3, old) };
        /* The last does not check, and its name still stands for something. */
        assert(check_review(pins, own) && item_of(EDIT_KIND_REBOUND, "w.s.x.show"));
    }
}

/* A comment that is no definition's is a change like any other. */
static void file_comments(void) {
    struct fixture old[] = { { "w.g", "fn a = 1\n\n-- Old\n\nfn b = 2\n" }, { NULL, NULL } };
    struct fixture ours[] = {
        { "w.g", "-- About\n\nfn a = 1\n\n-- New\n\nfn b = 2\n\n-- New\n\nfn c = 3\n" },
        { NULL, NULL }
    };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, ours), pin(2, 3, old) };
    struct fixture       kept[] = {
        { "w.g", "fn a = 1\n\nfn b = 2\n\n-- New\n\nfn c = 3\n" }, { NULL, NULL }
    };
    assert(check_review(pins, kept) && !asks());
    uint32_t lost = 0, found = 0, gone = 0;
    for (uint32_t i = 0; i < seen_count; i++) {
        if (!seen[i].item.header)
            continue;
        assert(seen[i].item.kind == EDIT_KIND_OURS && !strcmp(seen[i].item.name, "w.g"));
        gone += !strcmp(seen[i].text[0], "-- Old") && !strcmp(seen[i].text[1], "absent")
             && !strcmp(seen[i].text[3], "absent");
        lost += strcmp(seen[i].text[1], "absent") && !strcmp(seen[i].text[3], "absent");
        found += !strcmp(seen[i].text[1], "-- New") && !strcmp(seen[i].text[3], "-- New");
        for (uint32_t k = 0; k < i; k++)
            assert(memcmp(seen[k].item.key, seen[i].item.key, 32));
    }
    assert(gone == 1 && lost == 2 && found == 1);
}

/* What a selection binds is read before the project and is never merged,
 * even when the two sides reach different definitions of it. */
static void bound(void) {
    struct fixture old[] = {
        { "lib.g", "fn a -> int = 1\n" }, { "x.g", "fn e -> int = lib.a ()\n" }, { NULL, NULL }
    };
    struct fixture more[] = {
        { "lib.g", "fn a -> int = 1\nfn b -> int = 2\n" },
        { "x.g", "fn e -> int = lib.a ()\nfn f -> int = lib.b ()\n" },
        { NULL, NULL }
    };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, old), pin(2, 3, more) };
    assert(plan_review(pins, more, NULL, 0) && item_of(EDIT_KIND_THEIRS, "lib.b"));
    for (uint32_t i = 0; i < 3; i++)
        pins[i].first_file = 1;
    seen_count = 0;
    assert(edit_review(
        pins, NULL, &pins[1].first_file, NULL, 0, overlay, more, remember, NULL, &group));
    assert(seen_count == 1 && item_of(EDIT_KIND_THEIRS, "x.f") && group.count == 1);
}

/* ---- edits and what follows from them ------------------------------------- */

static void reviewed_values(const struct edit_snapshot pins[3], const struct fixture* candidate) {
    struct edit_snapshot all[4] = { pins[0], pins[1], pins[2], pin(3, 9, candidate) };
    assert(all[3].ck);
    seen_count = 0;
    edit_values(all, NULL, remember, NULL, &group);
    for (uint32_t i = 0; i < seen_count; i++) {
        static const uint8_t none[32];
        assert(seen[i].item.kind == (i % 2 ? EDIT_KIND_VALUE : EDIT_KIND_WRITTEN));
        assert(!memcmp(seen[i].item.key, none, 32) && !memcmp(seen[i].item.holds, none, 32));
        assert(i % 2 == 0 || !strcmp(seen[i].item.name, seen[i - 1].item.name));
    }
}

static void expect_values(const char* name, const char* const want[4]) {
    const struct seen* v = item_of(EDIT_KIND_VALUE, name);
    assert(v);
    for (uint32_t s = 0; s < 4; s++)
        assert(!strcmp(v->text[s], want[s]));
}

/* Only what the candidate writes otherwise is sent with its text. */
static bool reads_alike(const char* name) {
    const struct seen* w = item_of(EDIT_KIND_WRITTEN, name);
    assert(w);
    for (uint32_t s = 0; s < 3; s++)
        if (strcmp(w->text[s], "absent"))
            return false;
    return true;
}

/* Ben changes ACCENT, and nobody HIGHLIGHT. Anna writes 14 another way. */
static void consequences(void) {
    struct fixture old[] = {
        { "t.g",
          "const ACCENT u32 = 0x2F6FD0\nconst HIGHLIGHT u32 = ACCENT\n"
          "const GLOW u32 = HIGHLIGHT + 1\nconst FONT_SIZE int = 14\nconst GAP int = 8\n" },
        { NULL, NULL }
    };
    struct fixture anna[] = {
        { "t.g",
          "const ACCENT u32 = 0x2F6FD0\nconst HIGHLIGHT u32 = ACCENT\n"
          "const GLOW u32 = HIGHLIGHT + 1\nconst FONT_SIZE int = 7 * 2\nconst GAP int = 8\n" },
        { NULL, NULL }
    };
    struct fixture ben[] = {
        { "t.g",
          "const ACCENT u32 = 0xFFD400\nconst HIGHLIGHT u32 = ACCENT\n"
          "const GLOW u32 = HIGHLIGHT + 1\nconst FONT_SIZE int = 14\nconst GAP int = 8\n" },
        { NULL, NULL }
    };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, anna), pin(2, 3, ben) };
    assert(plan_review(pins, anna, NULL, 0) && !asks());
    assert(item_of(EDIT_KIND_THEIRS, "t.ACCENT") && item_of(EDIT_KIND_OURS, "t.FONT_SIZE"));
    assert(seen_count == 2); /* the review itself has no word of HIGHLIGHT */
    struct fixture merged[] = {
        { "t.g",
          "const ACCENT u32 = 0xFFD400\nconst HIGHLIGHT u32 = ACCENT\n"
          "const GLOW u32 = HIGHLIGHT + 1\nconst FONT_SIZE int = 7 * 2\nconst GAP int = 8\n" },
        { NULL, NULL }
    };
    expect_file("t.g", merged[0].text);
    reviewed_values(pins, merged);
    assert(seen_count == 8 && !asks());
    const char* const accent[] = { "3108816", "3108816", "16765952", "16765952" };
    const char* const glow[] = { "3108817", "3108817", "16765953", "16765953" };
    const char* const size[] = { "14", "14", "14", "14" };
    expect_values("t.ACCENT", accent);
    expect_values("t.HIGHLIGHT", accent);
    expect_values("t.GLOW", glow);
    expect_values("t.FONT_SIZE", size);
    assert(!reads_alike("t.ACCENT") && !reads_alike("t.FONT_SIZE"));
    assert(reads_alike("t.HIGHLIGHT") && reads_alike("t.GLOW"));
    assert(
        !strcmp(item_of(EDIT_KIND_WRITTEN, "t.FONT_SIZE")->text[3], "const FONT_SIZE int = 7 * 2"));

    /* A person's unfinished candidate. What stands is told, and the rest
     * is unknown rather than what it was. */
    struct fixture broken[] = {
        { "t.g",
          "const ACCENT u32 = true\nconst HIGHLIGHT u32 = ACCENT\n"
          "const GLOW u32 = 9\nconst FONT_SIZE int = 15\nfn bad -> int = nowhere\n" },
        { NULL, NULL }
    };
    pins[0] = pin(0, 1, old);
    pins[1] = pin(1, 2, anna);
    pins[2] = pin(2, 3, ben);
    reviewed_values(pins, broken);
    expect_values("t.ACCENT", (const char* const[]){ "3108816", "3108816", "16765952", "" });
    expect_values("t.HIGHLIGHT", (const char* const[]){ "3108816", "3108816", "16765952", "" });
    expect_values("t.GLOW", (const char* const[]){ "3108817", "3108817", "16765953", "9" });
    expect_values("t.FONT_SIZE", (const char* const[]){ "14", "14", "14", "15" });
    expect_values("t.GAP", (const char* const[]){ "8", "8", "8", "absent" });

    /* So does a qualified name of nothing, which the resolver says, in a
     * constant, what names it, a type and a function that one reaches. */
    static const char* const wrong[] = {
        "const LEFT int = t.nowhere\nconst NEXT int = LEFT\n",
        "const LEFT lib.T = 1\nconst NEXT int = 2 * t.LEFT\n",
        "type Run = rec run prog int, n int\nfn start n int = t.helper n\n"
        "const LEFT int = t.nowhere\nconst NEXT int = LEFT\n"
        "const RUN Run = Run { run = prog start, n = LEFT }\n",
    };
    for (uint32_t i = 0; i < sizeof wrong / sizeof wrong[0]; i++) {
        char text[600];
        snprintf(text, sizeof text, "%s%s", old[0].text, wrong[i]);
        struct fixture typing[] = { { "t.g", text }, { NULL, NULL } };
        for (uint32_t s = 0; s < 3; s++)
            pins[s] = pin(s, (uint8_t)(s + 1), old);
        reviewed_values(pins, typing);
        assert(seen_count == (i == 2 ? 6 : 4));
        const char* const unknown[] = { "absent", "absent", "absent", "" };
        expect_values("t.LEFT", unknown);
        expect_values("t.NEXT", unknown);
        if (i == 2)
            expect_values("t.RUN", unknown);
    }
    /* A program that does not check leaves the constant that names it. */
    struct fixture running[] = {
        { "t.g",
          "type Run = rec run prog int, n int\nfn start n int = t.helper n\n"
          "const RUN Run = Run { run = prog start, n = 1 }\nconst GAP int = 8\n" },
        { NULL, NULL }
    };
    reviewed_values(pins, running);
    expect_values(
        "t.RUN",
        (const char* const[]){ "absent", "absent", "absent", "{ run = prog t.start, n = 1 }" });
    assert(!item_of(EDIT_KIND_VALUE, "t.GAP"));
}

/* A constant that names another one after a merge has its text and a new
 * value. Every kind of value reads as what it is. */
static void value_kinds(void) {
#define KINDS(a, b, c, d, e, f, g)                                                           \
    "type Size = rec w int, h f32, on bool, name buffer 8 byte, run prog int\n"              \
    "fn start n int = {}\nfn other n int = {}\n"                                             \
    "const N int = " a "\nconst F float = " b "\nconst B bool = N > 0\nconst S str = " c     \
    "\nconst U u64 = " d "\nconst H f32 = " e "\nconst R Size = Size { w = N, h = H, on = B" \
    ", name = " f ", run = prog " g " }\nconst Z Size = Size { w = 1 }\n"
    struct fixture old[] = {
        { "k.g", KINDS("-3", "0.1", "\"a\"", "1", "0.1", "\"x\"", "start") }, { NULL, NULL }
    };
    struct fixture new[] = {
        { "k.g",
          KINDS("4", "0.5 * 3.0", "\"b\\n\"", "18446744073709551615", "2.5", "\"y\"", "other") },
        { NULL, NULL }
    };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, old), pin(2, 3, new) };
    reviewed_values(pins, new);
    assert(seen_count == 14 && !item_of(EDIT_KIND_VALUE, "k.Z"));
    expect_values("k.N", (const char* const[]){ "-3", "-3", "4", "4" });
    expect_values("k.F", (const char* const[]){ "0.1", "0.1", "1.5", "1.5" });
    expect_values("k.B", (const char* const[]){ "false", "false", "true", "true" });
    expect_values("k.S", (const char* const[]){ "\"a\"", "\"a\"", "\"b\\n\"", "\"b\\n\"" });
    expect_values(
        "k.U", (const char* const[]){ "1", "1", "18446744073709551615", "18446744073709551615" });
    expect_values("k.H", (const char* const[]){ "0.1", "0.1", "2.5", "2.5" });
    const char* before = "{ w = -3, h = 0.1, on = false, name = \"x\", run = prog k.start }";
    const char* after = "{ w = 4, h = 2.5, on = true, name = \"y\", run = prog k.other }";
    expect_values("k.R", (const char* const[]){ before, before, after, after });
    struct fixture one[] = {
        { "k.g",
          KINDS("-3", "0.1", "\"a\"", "1", "0.1", "\"x\"", "start") "const Y Size = Size { }\n" },
        { NULL, NULL }
    };
    pins[0] = pin(0, 1, old);
    pins[1] = pins[2] = pins[0];
    reviewed_values(pins, one);
    assert(seen_count == 2);
    expect_values(
        "k.Y",
        (const char* const[]){
            "absent",
            "absent",
            "absent",
            "{ w = 0, h = 0, on = false, name = \"\", run = prog }" });
}

/* An f32 has one value however many digits were written. */
static void narrow_value(void) {
    struct fixture       old[] = { { "k.g", "const H f32 = 0.1\n" }, { NULL, NULL } };
    struct fixture       new[] = { { "k.g", "const H f32 = 0.10000000001\n" }, { NULL, NULL } };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, old), pin(2, 3, new) };
    reviewed_values(pins, new);
    expect_values("k.H", (const char* const[]){ "0.1", "0.1", "0.1", "0.1" });
    struct fixture third[] = { { "k.g", "const H f32 = 1.0 / 3.0\n" }, { NULL, NULL } };
    struct fixture digits[] = { { "k.g", "const H f32 = 0.33333334\n" }, { NULL, NULL } };
    struct fixture odd[] = { { "k.g", "const H f32 = 16777217.0\n" }, { NULL, NULL } };
    pins[0] = pin(0, 1, third);
    pins[1] = pin(1, 2, digits);
    pins[2] = pin(2, 3, third);
    reviewed_values(pins, odd);
    expect_values(
        "k.H", (const char* const[]){ "0.33333334", "0.33333334", "0.33333334", "16777216" });
}

/* The nearer name that Ben adds gives Anna's untouched line another value. */
static void shadowed_value(void) {
    struct fixture old[] = {
        { "x.g", "const PAD int = 1\n" }, { "x/y.g", "const EDGE int = PAD\n" }, { NULL, NULL }
    };
    struct fixture near[] = {
        { "x.g", "const PAD int = 1\n" },
        { "x/y.g", "const EDGE int = PAD\n\nconst PAD int = 5\n" },
        { NULL, NULL }
    };
    struct edit_snapshot pins[3] = { pin(0, 1, old), pin(1, 2, old), pin(2, 3, near) };
    reviewed_values(pins, near);
    assert(seen_count == 4 && reads_alike("x.y.EDGE"));
    expect_values("x.y.EDGE", (const char* const[]){ "1", "1", "5", "5" });
    expect_values("x.y.PAD", (const char* const[]){ "absent", "absent", "5", "5" });
}

void edit_test(struct graph* g, struct out* err) {
    diagnostics = err;
    shadow(g);
    moves(g);
    offline();
    rebound();
    weather();
    destinations();
    destination_answers();
    spacing();
    shadowed();
    respaced();
    deleted();
    own_caller();
    own_names();
    file_comments();
    bound();
    consequences();
    value_kinds();
    narrow_value();
    shadowed_value();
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

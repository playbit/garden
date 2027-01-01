/* Small trees a build meets, and the same trees damaged every way one object
 * can be: each read by the whole tree and by the program's name. */
#define CASES
#include "probe.c"

static struct result a, b;
static int           bad;
static uint8_t*      memory;
#define BLOCKS 64u

static void must(int ok, const char* what) {
    if (!ok) {
        printf("FAILED %s: %s\n", what, said.s);
        exit(1);
    }
}

static void fresh(void) {
    uint8_t key[32] = { 7 };
    memset(memory, 0, (size_t)BLOCKS * KV_BLOCK_SIZE);
    memset(&store, 0, sizeof store);
    must(kv_open(&store, memory, 1, BLOCKS, 1, 0) == 0, "open");
    static char* work;
    if (!work)
        work = malloc(graph_work_bytes());
    static struct out out = { say, &said };
    memset(&g, 0, sizeof g);
    said.len = 0;
    graph_attach(&g, &store, work, 1, &out, &out);
    must(graph_make(&g, key, 1) == 0 && graph_open(&g, "main", "w") == 0, "make");
}

static void put(const char* ns, const char* text) {
    said.len = 0;
    must(graph_put(&g, "w", ns, text, (uint32_t)strlen(text), NULL) == 0, text);
}

static void root_of(const char* where, uint8_t root[32]) {
    struct where w;
    must(graph_begin(&g) && graph_where_get(&g, where, &w), "where");
    memcpy(root, w.root, 32);
    graph_end(&g, 0);
}

static void at_root(struct result* r, const uint8_t root[32], const char* name, int named) {
    memset(r, 0, sizeof *r);
    said.len = 0;
    said.s[0] = 0;
    must(graph_begin(&g), "begin");
    r->status = steps(r, root, name, named);
    graph_end(&g, 0);
    r->read_objects = g.cost.objects;
    r->said = said;
}

static void both(const char* what, const uint8_t root[32], const char* name) {
    at_root(&a, root, name, 0);
    at_root(&b, root, name, 1);
    int eq = equal(&a, &b);
    bad += !eq;
    printf("%-44s %-6s tree %d/%d named %d/%d\n", what, eq ? "same" : "DIFFER", a.status, a.stage,
           b.status, b.stage);
    if (a.said.len || b.said.len)
        printf("    tree:  %s", a.said.len ? a.said.s : "\n");
    if (!eq)
        printf("    named: %s", b.said.len ? b.said.s : "\n");
}

static void now_both(const char* what, const char* name) {
    uint8_t root[32];
    root_of("w", root);
    both(what, root, name);
}

/* ---- damage ------------------------------------------------------------------ */

struct object {
    uint8_t  hash[32];
    uint8_t* bytes;
    uint32_t len;
};
static struct object objects[4096];
static uint32_t      object_count;

static void objects_read(void) {
    struct kvt_cursor c;
    uint8_t           prefix = KEY_OBJECT;
    object_count = 0;
    must(graph_begin(&g), "begin");
    for (int64_t r = kvt_seek(&g.t, g.r0, &c, &prefix, 1); !r && c.key[0] == prefix;
         r = kvt_next(&g.t, &c)) {
        struct object* o = &objects[object_count++];
        memcpy(o->hash, c.key + 1, 32);
        o->len = c.e.value_len;
        o->bytes = malloc(o->len);
        memcpy(o->bytes, c.e.value, o->len);
    }
    graph_end(&g, 0);
}

static void set(const uint8_t hash[32], const uint8_t* bytes, uint32_t len) {
    uint8_t key[33] = { KEY_OBJECT };
    memcpy(key + 1, hash, 32);
    must(kvt_begin_write(&g.t, 0, 1) >= 0
             && (bytes ? kvt_put(&g.t, KV_WRITER, key, 33, bytes, len)
                       : kvt_del(&g.t, KV_WRITER, key, 33)) >= 0
             && kvt_commit(&g.t, KV_WRITER) >= 0,
         "damage");
}

static void add(const uint8_t* bytes, uint32_t len, uint8_t hash[32]) {
    sha256(bytes, len, hash);
    set(hash, bytes, len);
    must(object_count < sizeof objects / sizeof objects[0], "objects");
    struct object* o = &objects[object_count++];
    memcpy(o->hash, hash, 32);
    o->bytes = malloc(len);
    memcpy(o->bytes, bytes, len);
    o->len = len;
}

/* The namespace top with old replaced by new below it: 1 and its hash. */
static int swapped(const uint8_t top[32], const uint8_t old[32], const uint8_t new[32],
                   uint8_t out[32]) {
    uint32_t i = 0;
    while (i < object_count && memcmp(objects[i].hash, top, 32))
        i++;
    if (i == object_count || objects[i].bytes[0] != KIND_NS)
        return 0;
    struct object*   o = &objects[i];
    struct ns_object ns;
    struct ns_item   it;
    must(graph_ns_parse(&g, o->bytes + 1, o->len - 1, &ns, "top"), "top");
    uint32_t off = ns.entries_off;
    for (uint32_t k = 0; k < ns.entries + ns.children; k++, off += it.size) {
        graph_item_at(ns.b, ns.len, off, k >= ns.entries, &it);
        uint8_t below[32];
        if (it.tag == TAG_FREE)
            continue;
        if (!memcmp(it.hash, old, 32))
            memcpy(below, new, 32);
        else if (it.tag != TAG_NS || !swapped(it.hash, old, new, below))
            continue;
        uint8_t* copy = malloc(o->len);
        memcpy(copy, o->bytes, o->len);
        memcpy(copy + (it.hash - o->bytes), below, 32);
        add(copy, o->len, out);
        free(copy);
        return 1;
    }
    return 0;
}

static void reroot(const uint8_t from[32], const uint8_t to[32], const uint8_t root[32],
                   uint8_t out[32]) {
    must(swapped(root, from, to, out), "reroot");
}

/* A recursive group is in its namespaces by its selectors. */
static int group_swapped(const uint8_t root[32], const uint8_t old[32], const uint8_t new[32],
                         uint8_t out[32]) {
    uint8_t sel[37] = { KIND_MEMBER }, was[32], is[32];
    int     any = 0;
    memcpy(out, root, 32);
    for (uint32_t i = 0; i < 2; i++) {
        uint8_t next[32];
        put32(sel + 33, i);
        memcpy(sel + 1, old, 32);
        sha256(sel, 37, was);
        memcpy(sel + 1, new, 32);
        add(sel, 37, is);
        if (swapped(out, was, is, next)) {
            memcpy(out, next, 32);
            any = 1;
        }
    }
    return any;
}

static struct result intact;
static struct {
    char    name[DEF_STR_MAX];
    uint8_t hash[32];
} members[512];
static uint32_t member_count;

/* The hash a tree gives a full name, by nothing but its namespace objects. */
static int looked_up(const uint8_t root[32], const char* full, uint8_t hash[32]) {
    uint8_t at[32];
    memcpy(at, root, 32);
    for (;;) {
        const char*      dot = strchr(full, '.');
        uint32_t         len = dot ? (uint32_t)(dot - full) : (uint32_t)strlen(full), off, k = 0;
        const uint8_t*   bytes;
        uint32_t         size;
        struct ns_object n;
        struct ns_item   it;
        if (!graph_object_get(&g, g.r0, at, KIND_NS, &bytes, &size)
            || !graph_ns_parse(&g, bytes, size, &n, "test"))
            return 0;
        for (off = n.entries_off; k < n.entries + n.children; k++, off += it.size) {
            graph_item_at(bytes, size, off, k >= n.entries, &it);
            if (it.tag != TAG_FREE && it.name_len == len && !memcmp(it.name, full, len))
                break;
        }
        if (k == n.entries + n.children)
            return 0;
        memcpy(at, it.hash, 32);
        if (!dot)
            break;
        full = dot + 1;
    }
    memcpy(hash, at, 32);
    return 1;
}

/* The full names in the program's compiler input, and their hashes. */
static void members_read(const uint8_t root[32], const uint8_t source[32]) {
    static struct source_member m[64];
    member_count = 0;
    must(graph_begin(&g) && share_source(&g, source, 1, &inv) == SHARE_OK, "members");
    for (uint32_t i = 0; i < inv.count; i++) {
        const uint8_t* b;
        int            n = share_lookup(&g, inv.entries[i].hash, &b);
        if (*b != KIND_GROUP)
            continue;
        uint32_t count = get32(b + 1);
        must(count <= 64 && graph_group_read(b + 5, (uint32_t)n - 5, count, m), "group");
        for (uint32_t k = 0; k < count; k++) {
            strcpy(members[member_count].name, m[k].name);
            must(looked_up(root, m[k].name, members[member_count++].hash), m[k].name);
        }
    }
    graph_end(&g, 0);
}

static int members_hold(const uint8_t root[32]) {
    uint8_t hash[32];
    int     ok = graph_begin(&g);
    for (uint32_t i = 0; ok && i < member_count; i++)
        ok = looked_up(root, members[i].name, hash) && !memcmp(hash, members[i].hash, 32);
    graph_end(&g, 0);
    return ok;
}

static unsigned      tried, refused, scoped;

/* A named read may succeed where the whole tree does not, for damage its
 * closure does not meet: it gives exactly the intact program, and the damaged
 * tree still has each of its definitions under its name. */
static void judge(const char* what, uint32_t i, const uint8_t root[32], const char* name) {
    at_root(&a, root, name, 0);
    at_root(&b, root, name, 1);
    tried++;
    int ok;
    if (a.status == 0)
        ok = equal(&a, &b);
    else if (b.status == 0)
        ok = !memcmp(b.program, intact.program, 32) && !memcmp(b.source, intact.source, 32)
          && !memcmp(b.input, intact.input, 32) && !memcmp(b.needs, intact.needs, 32)
          && members_hold(root);
    else
        ok = b.said.len != 0;
    refused += b.status != 0;
    scoped += a.status != 0 && b.status == 0;
    if (!ok) {
        bad++;
        printf("WRONG %s object %u kind %d for %s: tree %d/%d %s  named %d/%d %s\n", what, i,
               i < object_count ? objects[i].bytes[0] : -1, name, a.status, a.stage, a.said.s,
               b.status, b.stage, b.said.s);
    }
}

static void damage(const char* name) {
    uint8_t root[32];
    root_of("w", root);
    at_root(&intact, root, name, 0);
    must(intact.status == 0, name);
    members_read(root, intact.source);
    objects_read();
    tried = refused = scoped = 0;
    for (uint32_t i = 0; i < object_count; i++) {
        struct object* o = &objects[i];
        set(o->hash, NULL, 0);
        judge("missing", i, root, name);
        uint8_t* bytes = malloc(o->len);
        memcpy(bytes, o->bytes, o->len);
        bytes[o->len / 2] ^= 1;
        set(o->hash, bytes, o->len);
        judge("altered", i, root, name);
        free(bytes);
        set(o->hash, o->bytes, o->len);
    }
    printf("%s: missing or altered: %u reads, %u refused, %u built past damage outside the closure\n",
           name, tried, refused, scoped);
    tried = refused = scoped = 0;
    /* A namespace entry or a recorded edge that gives another definition,
     * each object correctly hashed. Every pair. */
    uint32_t count = object_count;
    for (uint32_t i = 0; i < count; i++) {
        struct object* o = &objects[i];
        if (o->bytes[0] != KIND_NS && o->bytes[0] != KIND_GROUP)
            continue;
        for (uint32_t j = 0; j < count; j++) {
            uint8_t* at = memmem(o->bytes, o->len, objects[j].hash, 32);
            if (!at)
                continue;
            for (uint32_t k = 0; k < count; k++) {
                if (k == j || objects[k].bytes[0] != objects[j].bytes[0])
                    continue;
                uint8_t* bytes = malloc(o->len);
                uint8_t  hash[32], top[32];
                memcpy(bytes, o->bytes, o->len);
                memcpy(bytes + (at - o->bytes), objects[k].hash, 32);
                add(bytes, o->len, hash);
                free(bytes);
                if (!memcmp(o->hash, root, 32)) {
                    memcpy(top, hash, 32);
                } else {
                    /* One that only an older tree holds is not this root's. */
                    if (!swapped(root, o->hash, hash, top)
                        && !(o->bytes[0] == KIND_GROUP && group_swapped(root, o->hash, hash, top)))
                        continue;
                }
                judge("swapped", i, top, name);
                while (object_count > count)
                    free(objects[--object_count].bytes);
            }
        }
    }
    /* And a namespace without one of its definitions. */
    for (uint32_t i = 0; i < count; i++) {
        struct object*   o = &objects[i];
        struct ns_object ns;
        struct ns_item   it;
        if (o->bytes[0] != KIND_NS)
            continue;
        must(graph_ns_parse(&g, o->bytes + 1, o->len - 1, &ns, "test"), "parse");
        uint32_t off = ns.entries_off;
        for (uint32_t k = 0; k < ns.entries; k++, off += it.size) {
            uint8_t hash[32], top[32];
            graph_item_at(ns.b, ns.len, off, 0, &it);
            uint8_t* bytes = malloc(o->len);
            memcpy(bytes, o->bytes, 1 + off);
            memcpy(bytes + 1 + off, ns.b + off + it.size, ns.len - off - it.size);
            put32(bytes + 1 + 4, ns.entries - 1);
            add(bytes, o->len - it.size, hash);
            free(bytes);
            int of_root = !memcmp(o->hash, root, 32);
            if (of_root)
                memcpy(top, hash, 32);
            if (of_root || swapped(root, o->hash, hash, top))
                judge("removed", i, top, name);
            while (object_count > count)
                free(objects[--object_count].bytes);
        }
    }
    printf("%s: entries and edges swapped or removed: %u trees, %u refused, %u built past damage outside the "
           "closure\n",
           name, tried, refused, scoped);
}

/* One more definition in a stored namespace, its callers' records as they
 * were: what a tree holds when a record left out a name. */
static void slip_in(const char* ns, const char* name, const char* text, uint8_t out[32]) {
    uint8_t      root[32], from[32], def[32], group[32], hash[32];
    static uint8_t o[1 << 16];
    root_of("w", root);
    for (uint32_t i = 0; i < object_count; i++)
        free(objects[i].bytes);
    objects_read();
    memcpy(from, root, 32);
    must(graph_begin(&g), "begin");
    struct ns_object n;
    const uint8_t*   bytes;
    uint32_t         len;
    must(graph_object_get(&g, g.r0, root, KIND_NS, &bytes, &len)
             && graph_ns_parse(&g, bytes, len, &n, "root"), "root");
    if (*ns) {
        struct ns_item it;
        uint32_t       off = n.children_off, found = 0;
        for (uint32_t i = 0; i < n.children && !found; i++, off += it.size) {
            graph_item_at(bytes, len, off, 1, &it);
            found = it.name_len == strlen(ns) && !memcmp(it.name, ns, it.name_len);
        }
        must((int)found, "slip ns");
        memcpy(from, it.hash, 32);
        must(graph_object_get(&g, g.r0, from, KIND_NS, &bytes, &len)
                 && graph_ns_parse(&g, bytes, len, &n, ns), "ns");
    }
    uint32_t at = n.children_off;
    o[0] = KIND_NS;
    memcpy(o + 1, bytes, at);
    uint8_t* p = o + 1 + at;
    *p++ = TAG_DEF;
    *p++ = (uint8_t)strlen(name);
    memcpy(p, name, strlen(name));
    p += strlen(name);
    uint8_t* slot = p;
    p += 32;
    memcpy(p, bytes + at, len - at);
    p += len - at;
    put32(o + 1 + 4, n.entries + 1);
    graph_end(&g, 0);
    static uint8_t t[4096];
    t[0] = KIND_DEF;
    memcpy(t + 1, text, strlen(text));
    add(t, 1 + (uint32_t)strlen(text), def);
    uint32_t k = 5;
    t[0] = KIND_GROUP;
    put32(t + 1, 1);
    k += (uint32_t)sprintf((char*)t + k, "%s%s%s", ns, *ns ? "." : "", name) + 1;
    memcpy(t + k, def, 32);
    put32(t + k + 32, 0);
    add(t, k + 36, group);
    memcpy(slot, group, 32);
    add(o, (uint32_t)(p - o), hash);
    if (*ns)
        reroot(from, hash, root, out);
    else
        memcpy(out, hash, 32);
}

int main(int argc, char** argv) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    int part = argc > 1 ? atoi(argv[1]) : -1;
    must(posix_memalign((void**)&memory, 1 << 16, (size_t)BLOCKS * KV_BLOCK_SIZE) == 0, "memory");
    uint8_t root[32], old[32];

    if (part < 0 || part == 0) {
        fresh();
        put("lib", "fn count -> int = 41\n\nconst SIZE int = 7\n\ntype Pair = rec a int, b int\n\n"
                   "type Shape = enum Circle r int | Square w int\n\nfn first p Pair -> int = p.a\n\n"
                   "fn same v T -> T = v\n");
        put("app", "fn main = exit (lib.count ())\n");
        put("app.deep", "fn main = exit (lib.same (lib.first lib.Pair { a = 1, b = lib.SIZE }))\n");
        put("", "fn top -> int = 3\n");
        now_both("a program", "app.main");
        now_both("types, a constant and a generic", "app.deep.main");
        now_both("no such name", "app.none");
        now_both("no such namespace", "none.main");
        now_both("a namespace", "app.deep");
        now_both("the empty name", "");
        now_both("a trailing dot", "app.");
        now_both("a constructor", "lib.Circle");
        now_both("a constant", "lib.SIZE");
        now_both("a type", "lib.Pair");
        now_both("a generic function", "lib.same");
        now_both("a function with a result", "lib.count");
        now_both("a root definition", "top");
        root_of("w", old);
        damage("app.deep.main");
    }
    if (part < 0 || part == 1) {
        fresh();
        put("lib", "fn count -> int = 41\n");
        put("lib.sub", "fn count -> int = 41\n\ntype T = int\n");
        put("app", "fn main = exit (lib.count ())\n");
        put("app.two", "fn main = exit (lib.sub.count ())\n\nfn typed x lib.sub.T -> int = 1\n\n"
                       "fn other = exit (typed 1)\n");
        put("bare", "fn main = exit (nothing ())\n\nfn field = exit nothing.x\n\nfn dotted = exit "
                    "(app.two.nothing ())\n\nfn full = exit (@lib.nothing ())\n\nfn farther = exit "
                    "(@lib.none.nothing ())\n\nfn upper x lib.Nothing -> int = 1\n\nfn uses = exit "
                    "(upper 1)\n\nfn own = exit (bare.child.nothing ())\n");
        put("bare.child", "fn present -> int = 1\n");
        must(graph_delete(&g, "w", "lib.count") == 0, "delete");
        must(graph_delete(&g, "w", "lib.sub.count") == 0 && graph_delete(&g, "w", "lib.sub.T") == 0,
             "delete");
        now_both("a retired callee", "app.main");
        now_both("a retired callee, its namespace gone", "app.two.main");
        now_both("a retired type, its namespace gone", "app.two.other");
        now_both("an unresolved name", "bare.main");
        now_both("an unresolved name with a field", "bare.field");
        now_both("unresolved under a namespace", "bare.dotted");
        now_both("unresolved under a full namespace", "bare.full");
        now_both("unresolved past a namespace", "bare.farther");
        now_both("an unresolved type", "bare.uses");
        now_both("unresolved under its own child", "bare.own");
    }
    if (part < 0 || part == 2) {
        fresh();
        put("x", "fn retired v T -> T\n\nfn main = exit (retired 1)\n\nfn independent = exit 0\n");
        now_both("a declaration without a body", "x.main");
        now_both("beside a declaration without a body", "x.independent");
        put("x", "fn broken = exit (1 + \"a\")\n\nfn far -> int = \"no\"\n\nfn reach = exit (far ())\n");
        now_both("beside a broken program", "x.independent");
        now_both("a broken program", "x.broken");
        now_both("a broken definition it reaches", "x.reach");
        put("y", "fn one -> int = \"a\"\n\nfn two -> int = \"b\"\n");
        put("b", "fn three -> int = \"c\"\n");
        put("x", "fn many = exit (y.two () + b.three () + y.one ())\n");
        now_both("several errors, in order", "x.many");
    }
    if (part < 0 || part == 3) {
        fresh();
        put("", "type P = rec n opt link Q, v int\n\ntype Q = rec n opt link P, v int\n");
        put("r", "fn even n int -> bool = if n == 0 then true else s.odd (n - 1)\n");
        put("s", "fn odd n int -> bool = if n == 0 then false else r.even (n - 1)\n");
        put("r", "fn main = {\n  let p = P { v = 3 }\n  if r.even p.v then exit 1\n}\n");
        now_both("functions that call each other", "r.main");
        put("r", "fn main = {\n  let p = P { v = 3 }\n  exit p.v\n}\n");
        now_both("types that hold each other", "r.main");
        damage("r.main");
    }
    if (part < 0 || part == 4) {
        fresh();
        put("k", "const START int = 9\n\nfn seed -> int = START + 1\n\npersist total int\n\n"
                 "global seen int = seed ()\n\nfn main = {\n  total = total + seen\n  exit total\n}\n");
        put("p", "fn child = exit 2\n\nfn main = {\n  if let _ = spawn prog child then print \"up\"\n}\n");
        now_both("persistent data and its initializer", "k.main");
        now_both("a program that starts another", "p.main");
        root_of("w", old);
        put("p", "fn child = exit 3\n");
        now_both("its child changed", "p.main");
        both("the older tree, its child unchanged", old, "p.main");
        damage("p.main");
    }
    if (part < 0 || part == 5) {
        fresh();
        put("s", "fn work -> int = 5\n\nfn main = {\n  let h = sourceof work\n  exit (int h[0])\n}\n");
        now_both("sourceof", "s.main");
        put("n", "fn amount -> int = 41\n");
        put("n.mine", "fn main = exit (amount ())\n");
        put("n.mine", "fn amount -> int = 90\n");
        now_both("a nearer name added later", "n.mine.main");
    }
    if (part < 0 || part == 6) {
        fresh();
        put("z", "fn gone -> int = 1\n\nfn main = exit (gone ())\n\nfn clock = { let _ = monotime ()\n "
                 "print \"on\" }\n\nfn size x byte = print \"b\"\n\nfn word = size 1\n");
        must(graph_delete(&g, "w", "z.gone") == 0, "delete");
        now_both("the record as it should be", "z.main");
        slip_in("z", "gone", "fn gone -> int = 1\n", root);
        both("a name its record calls unresolved", root, "z.main");
        slip_in("", "gone", "fn gone -> int = 1\n", root);
        both("the same, farther out", root, "z.main");
        slip_in("z", "monotime", "fn monotime -> int = 1\n", root);
        both("a builtin its tree defines", root, "z.clock");
        slip_in("", "byte", "const byte int = 1\n", root);
        both("a unit with a type's name", root, "z.word");
        slip_in("z", "byte", "fn byte -> int = 1\n", root);
        both("a function with a type's name", root, "z.word");
        slip_in("", "ancient", "fn ancient v T -> T\n", root);
        both("a builtin this compiler lacks, unused", root, "z.clock");
    }
    if (part < 0 || part == 7) {
        fresh();
        put("t", "fn f -> int = 1\n\nfn main = exit (f ())\n");
        root_of("w", root);
        must(graph_begin(&g) && graph_tree_read(&g, root, 1) == 0
                 && kvt_begin_write(&g.t, 0, 1) >= 0 && graph_tree_store(&g, SOURCE_TEXT_ONLY, old)
                 && kvt_commit(&g.t, KV_WRITER) >= 0, "text-only");
        graph_end(&g, 0);
        both("a tree of text alone", old, "t.main");
        both("no such name in a tree of text alone", old, "t.none");
    }
    if (part < 0 || part == 8) {
        fresh();
        put("m", "fn f -> int = 1\n\nfn main = exit (f ())\n");
        must(graph_commit(&g, "w", "one", "") == 0, "commit");
        root_of("main", old);
        at_root(&intact, old, "m.main", 1);
        must(graph_open(&g, "main", "v") == 0, "open");
        must(graph_put(&g, "v", "m", "fn f -> int = 2\n", 16, NULL) == 0
                 && graph_commit(&g, "v", "two", "") == 0, "commit two");
        root_of("main", root);
        both("main, moved", root, "m.main");
        must(memcmp(b.program, intact.program, 32) != 0, "the new main is another program");
        both("the commit main was at", old, "m.main");
        must(!memcmp(b.program, intact.program, 32), "the old commit keeps its program");
    }
    if (part < 0 || part == 9) {
        /* What the third check misses: the prelude's printers, which print
         * reaches without naming them, and constructors, which are no entries. */
        fresh();
        put("z", "fn lit = print \"on\"\n");
        now_both("print with no printers", "z.lit");
        slip_in("", "printflush", "fn printflush -> int = 1\n", root);
        both("a printer its record leaves out", root, "z.lit");
        fresh();
        put("z", "fn user = exit (take Circle)\n\nfn take n int -> int = n\n");
        now_both("an unresolved constructor", "z.user");
        slip_in("z", "Shape", "type Shape = enum Circle | Square\n", root);
        both("a constructor its record leaves out", root, "z.user");
    }
    printf("%s\n", bad ? "DIFFERENCES ABOVE" : "no difference");
    return bad != 0;
}

"""Splice the experiment into the instrumented export only."""
from pathlib import Path
from difflib import unified_diff

here = Path(__file__).resolve().parent
if not __debug__ or Path(".git").exists() or not Path("../.foundation-study").is_file():
    raise SystemExit("Run tools/foundation-study/run.sh from the repository root")
assert "study_ready" in Path("bedrock/boot.c").read_text()


def read(name):
    global p, s, old
    p = Path(name)
    s = old = p.read_text()


def put():
    p.write_text(s)
    lines = list(unified_diff(old.splitlines(), s.splitlines(), n=0))[2:]
    print(p, "removed", sum(x.startswith("-") for x in lines),
          "added", sum(x.startswith("+") for x in lines))


def sub(a, b):
    global s
    assert s.count(a) == 1, a
    s = s.replace(a, b)


def span(a, b, body=""):
    global s
    begin = s.index(a)
    end = s.index(b, begin + len(a))
    s = s[:begin] + body + s[end:]


read("bedrock/boot.c")
span("/* bedrock/boot.c", '#include "cell/boot.h"')
span("static uint8_t             slot_buf", "/* The value of key", "static int installed;\n")
sub("store_space_create(id, SYS_BOOT_SLOTS,", "store_space_create(id, 1,")
sub("    return (uint32_t)space;", '''    uint64_t blocks, gen, flags;
    store_space_info((uint32_t)space, id, &blocks, &gen, &flags);
    if (blocks != 1)
        bedrock_die("study refuses production boot Space");
    return (uint32_t)space;''')
sub("    if (!boot_build_worker())\n        return;\n", "")
power = s[s.index("static _Noreturn void power_off"):s.index("/* Packaged roots identify")]
boot = s[s.index("void boot_self"):s.index("void boot_root_say")]
span("/* The root's hash of a slot", "/* ---- The execve", power + boot + '''
void boot_root_choose(void) {
    if (word("slot="))
        power_off("no slot handoff");
    installed = 1;
    print_str(BEDROCK_STDERR, "study foundation A\\n");
}

int64_t boot_root_slot(void) { return installed ? 0 : -1; }
int boot_root_source(void) { return installed; }

void boot_request(char* path) {
    /* These are the verified public identities, never the build endpoint. */
    memcpy(path + 1, self_hash, 32);
    memcpy(path + 33, build_grants[1], 32);
    const char* system = word("system=");
    if (system && has_key(system, "previous") && !system[8])
        path[65] = 1;
    else if (system) {
        path[65] = 2;
        parse_hash(system, (uint8_t*)path + 66);
    }
}

''')
span('/* "key" and the decimal', '/* The execve, on the default', '''
static void next_env(const char** out) {
    uint64_t n = 0;
    uint64_t i = 0;
    for (; i < ENV_MAX && env[i] != NULL; i++) {
        int drop = has_key(env[i], "restart=") || program_path(env[i]) != NULL;
        for (uint32_t t = 0; t < TEST_WORDS; t++)
            drop |= has_key(env[i], test_words[t]);
        if (!drop)
            out[n++] = env[i];
    }
    if (i == ENV_MAX && env[i] != NULL)
        power_off("environment too large");
    out[n++] = "restart=1";
    out[n] = NULL;
}

''')
sub("static _Noreturn void execute(const char* path, int64_t slot) {",
    "_Noreturn void boot_restart(void) {\n    const char* path = self;")
sub("next_env(envp, slot);", "next_env(envp);")
sub("_Noreturn void boot_restart(void) {\n    execute(self, -1);\n}", "")
put()

read("bedrock/boot.h")
span("/* Then, the store open", "/* The run is over", '''void boot_root_choose(void);
int64_t boot_root_slot(void);
int boot_root_source(void);
void boot_request(char* path);
''')
put()

read("bedrock/main.c")
span("    m.flags |= boot_root_flags();", "    bedrock_send(init_endpoint", "    boot_request(m.path);\n")
for role in ("quic", "fs", "source", "fsclient"):
    sub(f'root ? boot_root_role("{role}=", {len(role)+1}) : env_value(envp, "{role}=") != NULL',
        f'!root && env_value(envp, "{role}=") != NULL')
span("/* Init of a root ended:", "void bedrock_init_dead", '''static _Noreturn void root_init_ended(int64_t code) {
    reports();
    bedrock_exit(code == 0 ? 0 : BEDROCK_EXIT_CELL_DEAD);
}

''')
sub('!boot_root_role("gardenap=", 9) && port_open(PORT_PEER)', 'port_open(PORT_PEER)')
sub('(boot_root_source() || boot_root_role("gpu=", 4)) && port_open(PORT_GPU)', 'port_open(PORT_GPU)')
sub('boot_root_role("vault=", 6) && vault_port_open()', '0')
span('    char                     by[48] = "from slot ', '    uint32_t flags;', '''
    const char* by = "installed";
    uint64_t size;
    uint32_t binary = cell_binary_load("/apps/init.bin", &size);
    uint8_t actual[32];
    sha256(object_at(binary)->host, size, actual);
    if (memcmp(actual, build_grants[1], 32))
        bedrock_die("installed init differs from manifest");
''')
put()

read("apps/source.c")
sub("if (!f->bedrock || arg == TY_ERR)", "if (f->bedrock || arg == TY_ERR)")
put()
read("src/sys/garden.g")
sub("{\n  bedrock platform.BEDROCK\n  desktop.root.run ready (binary platform.SOURCE)\n}",
    "{ desktop.root.run ready (binary platform.SOURCE) }")
put()

read("apps/init.c")
sub("static bool    promote_source, return_previous;", """static bool promote_source, return_previous, explicit_root;
static uint8_t requested[32];""")
span("            return_previous = (m->flags", "            pending_program_assets =", '''
            if (root_boot) {
                memcpy(bedrock_digest, m->path + 1, 32);
                memcpy(bootstrap_digest, m->path + 33, 32);
                return_previous = m->path[65] == 1;
                explicit_root = m->path[65] == 2;
                memcpy(requested, m->path + 66, 32);
            }
''')
span("static const char* const root_keys", "#define ROLE_COMPOSITOR")
span("struct root_line {", "static int hex_digit(char c) {")
span("/* A root's line of len bytes", "#define ROOT_SLOT_FREE")
span("static void root_binaries(void) {", "/* The boot space and the cache")
span("/* Every hash the slots name", "static int slot_named(", (here / "owner.c").read_text() + "\n")
span("/* A root's hash (cell/sys.h)", "/* The cached binary hash")
span("/* The rest of the slot is private", "struct boot_image {")
span("    memcpy(h->init_hash, answer.root.offline", "    memcpy(h->programs[0].code", '''
    if (answer.root.offline)
        return SYS_E_UNSUPPORTED;
    memcpy(h->init_hash, bootstrap_digest, 32);
    const uint8_t* corrupt = NULL;
''')
sub("if (!i && !memcmp(build.meta.bedrock, no_bedrock, 32))",
    "if (memcmp(build.meta.bedrock, no_bedrock, 32))")
span("    } else {\n        struct root_line r;", "    memcpy(root, h.root", "    } else return SYS_E_UNSUPPORTED;\n")
span("/* Replacing just the header", "/* Only the final content leaf")
sub("write_current(trial, sizeof *trial)", "write_current(trial)")
sub("write_current(&target, sizeof target)", "write_current(&target)")
sub("slot_at(SYS_BOOT_SLOT_GOOD), SYS_BLOCK_SIZE)", "slot_at(SYS_BOOT_SLOT_GOOD), sizeof target)")
sub("if (previous_read(&target) < 0)", "target = view[PREVIOUS];\n    if (!root_header(&target))")
span("    return write_current(slot_at((uint32_t)k), SYS_BLOCK_SIZE);", "/* ROOTS marks", '''
    const struct sys_boot_slot* target = slot_at((uint32_t)k);
    int64_t r = check_build(target);
    return r < 0 ? r : write_current(target);
}

''')
sub("void cell_main(const struct sys_boot_info* boot) {",
    (here / "start.c").read_text() + "\nvoid cell_main(const struct sys_boot_info* boot) {")
span("    if (return_previous)\n", "        roles();", '''    if (root_boot)
        start_selected();
    else {
''')
put()

read("host/macos/cli/main.swift")
span('    let bootstrap = standalone ? bundle + "/Contents/Resources/bootstrap"', '    let condition =')
sub('    if expected == nil { _ = try push(c, binary: bootstrap + "/bedrock") }\n', "")
sub("    var result = try stage()", "    let result = try stage()")
span("    } else if result == INIT_E_NOBINARY || result == INIT_E_NOGBOOT", "    if result == -39", "    }\n")
put()

# Only the export has this generated file. Keep the native pin, and make
# generating B incapable of changing any G input.
read("tools/platform-inputs.py")
span("content = (", "# A different spelling", """content = f'const SOURCE str = "{sha256(source.read_bytes()).hexdigest()}"\\n'.encode()

""")
sub('const BEDROCK str = "[0-9a-f]{64}"\\n', '')
put()
Path("src/sys/platform.g").unlink()

# Exercise a real checked desktop with the original operator and service
# checks. Review X, stage Y then X again. The old approval must be stale.
read("tests/installed-garden.py")
sub('body = original.replace("  desktop.root.run",', 'body = original.replace(" desktop.root.run",')
sub('assert f"{root} in slot current" in log(), log()', '''assert f"study root {root} build " in log(), log()
        from hashlib import sha256
        assert "study running " + sha256((BUILD / "bedrock").read_bytes()).hexdigest() in log()''')
sub('        assert f"committed {build} for next boot"', '''        for digest in (shipped, custom):
            condition = re.search(r"if=[0-9a-f]{64}", garden("roots", digest))[0]
            assert digest in garden("stage", digest, condition)
        stale = garden("choose", build, approval, ok=False)
        print("stale review", stale, flush=True)
        fresh, condition = re.search(r"garden: choose ([0-9a-f]{64}) (if=[0-9a-f]{64})", garden("roots")).groups()
        assert fresh == build and condition != approval
        approval = condition
        assert f"committed {build} for next boot"''')
put()

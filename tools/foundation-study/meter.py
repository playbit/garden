"""Apply identical guest instrumentation to both builds in a disposable export."""
from pathlib import Path

if not __debug__ or Path(".git").exists() or not Path("../.foundation-study").is_file():
    raise SystemExit("Run tools/foundation-study/run.sh from the repository root")
p = Path("bedrock/store_device.c")
s = p.read_text().replace('void ostore_host_read(', '''
uint64_t study_io[3];
void ostore_host_read(''')
s = s.replace('    uint8_t* p = buf;', '''    __atomic_fetch_add(study_io, 1, __ATOMIC_RELAXED);
    __atomic_fetch_add(study_io + 1, len, __ATOMIC_RELAXED);
    uint8_t* p = buf;''', 1).replace('    const uint8_t* p = buf;', '''    __atomic_fetch_add(study_io + 2, len, __ATOMIC_RELAXED);
    const uint8_t* p = buf;''', 1)
p.write_text(s)
p = Path("bedrock/store.c")
s = p.read_text().replace('uint64_t store_flush_end(void) {', '''
void study_meter(const char* phase) {
    extern uint64_t study_io[3];
    struct ostore_stats stats;
    ostore_stats(&st, &stats);
    print_str(BEDROCK_STDERR, "study ");
    print_str(BEDROCK_STDERR, phase);
    for (unsigned i = 0; i < 3; i++) {
        print_str(BEDROCK_STDERR, " ");
        print_u64(BEDROCK_STDERR, __atomic_load_n(study_io + i, __ATOMIC_RELAXED));
    }
    print_str(BEDROCK_STDERR, " ");
    print_u64(BEDROCK_STDERR, (stats.pages - stats.free_pages) * SYS_PAGE_SIZE);
    print_str(BEDROCK_STDERR, "\\n");
}
uint64_t store_flush_end(void) {''')
s = s.replace('    flushed = ostore_flush_end(&st);', '    flushed = ostore_flush_end(&st);\n    study_meter("sync");')
p.write_text(s.replace('void store_report(void) {', 'void store_report(void) {\n    if (device) study_meter("end");'))
p = Path("bedrock/boot.c")
s = p.read_text().replace('uint8_t build_grants[', '''
/* Called only for the installed first cell's own readiness line. */
void study_ready(void) {
    extern void study_meter(const char*);
    hash_self();
    print_str(BEDROCK_STDERR, "study running ");
    print_hash(self_hash);
    print_str(BEDROCK_STDERR, "\\n");
    study_meter("ready");
}

uint8_t build_grants[''')
p.write_text(s)
p = Path("bedrock/cell.c")
s = p.read_text().replace('    bool init = c == bedrock_init_cell;', '''
    bool init = c == bedrock_init_cell;
#if defined(__linux__) && defined(__aarch64__)
    static const char ready[] = "init: G root ready";
    if (init && n >= sizeof ready - 1 && !memcmp(output, ready, sizeof ready - 1)) {
        extern void study_ready(void);
        study_ready();
    }
#endif''', 1)
p.write_text(s)
with Path("bedrock/host.h").open("a") as f:
    f.write("\nextern uint64_t study_io[3];\nvoid study_ready(void);\n")
with Path("bedrock/test/ring_test.c").open("a") as f:
    f.write("\nuint64_t study_io[3];\nvoid study_ready(void) { abort(); }\n")

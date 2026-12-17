"""Instrument only the pinned export, after compiling the real G filesystem."""
import hashlib
from pathlib import Path
import struct

if Path(".git").exists() or not Path.cwd().parent.name.startswith("garden-immutable."):
    raise SystemExit("Use run.sh")
here = Path(__file__).resolve().parent
body = Path("_build/apps/fs.g.bin").read_bytes()
digest = hashlib.sha256(body).digest()
descriptor = struct.pack("<8sQqq32s", b"GRDNBLB1", len(body), 0, 0, digest)
blob = hashlib.sha256(descriptor).digest()
print("bytes", len(body), "B", digest.hex(), "ID", blob.hex())


def edit(file, old, new):
    p = Path(file)
    s = p.read_text()
    if s.count(old) != 1:
        raise ValueError((file, old))
    p.write_text(s.replace(old, new))


def array(name, data):
    return f'static const uint8_t {name}[] = {{' + ','.join(map(str, data)) + '};\n'


# Measure reads at the device and allocation from the store, under its lock.
edit("bedrock/store_device.c", "void ostore_host_read(", """
extern uint64_t study_io[2];
void ostore_host_read(""")
edit("bedrock/store_device.c", "    uint8_t* p = buf;", """
    __atomic_fetch_add(study_io, 1, __ATOMIC_RELAXED);
    __atomic_fetch_add(study_io + 1, len, __ATOMIC_RELAXED);
    uint8_t* p = buf;""")
edit("bedrock/store.c", "void store_report(void) {", r"""
uint64_t study_io[2];
void study_meter(void) {
    struct ostore_stats s;
    ostore_stats(&st, &s);
    print_str(BEDROCK_STDERR, "meter ");
    print_u64(BEDROCK_STDERR, __atomic_load_n(study_io, __ATOMIC_RELAXED));
    print_str(BEDROCK_STDERR, " ");
    print_u64(BEDROCK_STDERR, __atomic_load_n(study_io + 1, __ATOMIC_RELAXED));
    print_str(BEDROCK_STDERR, " ");
    print_u64(BEDROCK_STDERR, (s.pages - s.free_pages) * SYS_PAGE_SIZE);
    print_str(BEDROCK_STDERR, "\n");
}

void store_report(void) {
    if (device) study_meter();""")
edit("bedrock/cell.c", "    bool init = c == bedrock_init_cell;", r"""
    bool init = c == bedrock_init_cell;
    if (init && n == 6 && !memcmp(output, "meter\n", 6)) {
        extern void study_meter(void);
        study_meter();
    }""")

# Count actual bytes traversing the v3 read loop. Its MEM_COPY writes copy
# twice (cell/window.c and bedrock/cell.c). The control uses the dst branch.
edit("cell/binary_cache.c", "int64_t cell_binary_read(", """
uint64_t study_hash, study_copy;
int64_t cell_binary_read(""")
edit("cell/binary_cache.c", "            sha256_update(&sum, bytes, n);", """
            study_hash += n;
            study_copy += mem ? 2 * n : dst ? n : 0;
            sha256_update(&sum, bytes, n);""")
edit("apps/init.c", "    int64_t r = cell_binary_read(e, hash, writer, NULL);", """
    extern bool study_mapped;
    uint8_t* dest = study_mapped ? cell_mem_map(writer, NULL) : NULL;
    cell_assert(!study_mapped || dest);
    int64_t r = cell_binary_read(e, hash, dest ? 0 : writer, dest);""")
main = "void cell_main(const struct sys_boot_info* boot) {"
edit("apps/init.c", main, array("expected", digest) + array("descriptor", descriptor)
     + array("blob_id", blob) + f"enum {{ body_size = {len(body)} }};\n"
     + (here / "owner.c").read_text() + "\n" + main)
edit("apps/init.c", "    init_data = cell_root();", """    init_data = cell_root();
    study();""")
edit("apps/init.c", "        start_binary(fs, 0, boot);", """
        uint64_t start = cell_ticks();
        start_binary(fs, 0, boot);
        uint64_t elapsed = cell_ticks() - start;
        SAY("spawn_ns ");
        put_u64(elapsed * 1000000000 / cell_ticks_per_second());
        SAY("\\n");
        SAY("meter\\n");""")

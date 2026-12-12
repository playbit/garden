/* The immutable build binding in a source slot. The boot space is writable
 * only by init. Its checked Source and SDK establish the binding at stage. */
#ifndef CELL_BOOT_H
#define CELL_BOOT_H
#include "cell/sys.h"
#include "lib/sha256.h"

#define BOOT_PROGRAMS_MAX (SYS_BOOT_LINE_MAX / sizeof(struct sys_boot_program))

static inline void boot_binding(const struct sys_boot_slot* s, uint8_t out[32]) {
    struct sha256 h;
    sha256_init(&h);
    sha256_update(&h, "GRDNBOOT3", 9);
    sha256_update(&h, s->root, 32);
    sha256_update(&h, s->bedrock_hash, 32);
    sha256_update(&h, s->init_hash, 32);
    sha256_update(&h, &s->program_count, sizeof s->program_count);
    sha256_update(&h, s->programs, s->program_count * sizeof s->programs[0]);
    sha256_final(&h, out);
}
#endif

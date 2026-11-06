/* linux/host/elf.h: macOS has no <elf.h>. The kernel's host programs that
 * read ELF objects include it: scripts/mod (modpost, mk_elfconfig),
 * scripts/elf-parse.c and sorttable.c, arch/arm64/kernel/pi/relacheck.c and
 * arch/arm64/kvm/hyp/nvhe/gen-hyprel.c. linux/build.sh adds this directory
 * and the tree's include/uapi to HOSTCFLAGS. Nothing in Garden itself
 * includes it.
 *
 * The kernel's own UAPI header has every type and nearly every constant
 * those programs use; this adds the names it lacks, with the values from
 * the ELF specification and the processor supplements (AArch64, Arm, i386,
 * MIPS, SPARC). modpost names the Arm, i386 and MIPS relocations
 * unconditionally in its per-architecture code even though only the
 * AArch64 path runs. A program that needs more fails to compile and says
 * what. Interfaces are not code: AGENTS.md section 1.
 */
#ifndef GARDEN_HOST_ELF_H
#define GARDEN_HOST_ELF_H

#include <linux/elf.h>

/* The UAPI header defines ELF64_ST_BIND(x) as ELF_ST_BIND(x), and
 * scripts/mod/modpost.h undefines ELF_ST_BIND to redefine it as
 * ELF64_ST_BIND; the two go round in a circle. Bodies of their own, as
 * glibc's elf.h has them. */
#undef ELF32_ST_BIND
#undef ELF32_ST_TYPE
#undef ELF64_ST_BIND
#undef ELF64_ST_TYPE
#define ELF32_ST_BIND(x) ((x) >> 4)
#define ELF32_ST_TYPE(x) ((x) & 0xf)
#define ELF64_ST_BIND(x) ((x) >> 4)
#define ELF64_ST_TYPE(x) ((x) & 0xf)

#define SHT_SYMTAB_SHNDX   18
#define SHN_XINDEX         0xffff
#define STT_LOPROC         13
#define STT_SPARC_REGISTER 13 /* in SPARC's processor-specific range */

#define R_AARCH64_ABS64  257
#define R_AARCH64_PREL64 260

#define R_386_32   1
#define R_386_PC32 2

#define R_ARM_PC24            1
#define R_ARM_ABS32           2
#define R_ARM_REL32           3
#define R_ARM_THM_PC22        10 /* AAELF32 calls it R_ARM_THM_CALL */
#define R_ARM_CALL            28
#define R_ARM_JUMP24          29
#define R_ARM_THM_JUMP24      30
#define R_ARM_MOVW_ABS_NC     43
#define R_ARM_MOVT_ABS        44
#define R_ARM_THM_MOVW_ABS_NC 47
#define R_ARM_THM_MOVT_ABS    48
#define R_ARM_THM_JUMP19      51

#define R_MIPS_32   2
#define R_MIPS_26   4
#define R_MIPS_LO16 6

#endif /* GARDEN_HOST_ELF_H */

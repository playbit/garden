/* tests/idregs: prints the ID registers a cell sees, and checks them against
 * the ISA baseline in cell/sys.h (docs/m1.md 2.6, acceptance 7). */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

static void put_hex(uint64_t v) {
    static const char digits[] = "0123456789abcdef";
    char              buf[18] = "0x";
    for (uint64_t i = 0; i < 16; i++) {
        buf[2 + i] = digits[(v >> (60 - 4 * i)) & 0xf];
    }
    cell_write(buf, sizeof buf);
}

#define READ_ID(name)                                 \
    ({                                                \
        uint64_t v_;                                  \
        __asm__ volatile("mrs %0, " name : "=r"(v_)); \
        v_;                                           \
    })

static void show(const char* name, uint64_t v) {
    uint64_t n = 0;
    while (name[n] != 0) {
        n++;
    }
    SAY("idregs: ");
    cell_write(name, n);
    SAY(" = ");
    put_hex(v);
    SAY("\n");
}

/* Prints the register and checks the baseline fields; returns 1 when they
 * differ. */
static int check(const char* name, uint64_t v, uint64_t mask, uint64_t value) {
    show(name, v);
    if ((v & mask) != value) {
        SAY("idregs: NOT the baseline in the fields ");
        put_hex(mask);
        SAY(": wanted ");
        put_hex(value);
        SAY("\n");
        return 1;
    }
    return 0;
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int bad = 0;
    bad |= check(
        "ID_AA64PFR0_EL1 ",
        READ_ID("id_aa64pfr0_el1"),
        SYS_ID_AA64PFR0_MASK,
        SYS_ID_AA64PFR0_VALUE);
    bad |= check(
        "ID_AA64PFR1_EL1 ",
        READ_ID("id_aa64pfr1_el1"),
        SYS_ID_AA64PFR1_MASK,
        SYS_ID_AA64PFR1_VALUE);
    bad |= check(
        "ID_AA64ISAR0_EL1",
        READ_ID("id_aa64isar0_el1"),
        SYS_ID_AA64ISAR0_MASK,
        SYS_ID_AA64ISAR0_VALUE);
    bad |= check(
        "ID_AA64ISAR1_EL1",
        READ_ID("id_aa64isar1_el1"),
        SYS_ID_AA64ISAR1_MASK,
        SYS_ID_AA64ISAR1_VALUE);
    bad |= check(
        "ID_AA64ISAR2_EL1", READ_ID("S3_0_C0_C6_2"), SYS_ID_AA64ISAR2_MASK, SYS_ID_AA64ISAR2_VALUE);
    bad |= check(
        "ID_AA64MMFR0_EL1",
        READ_ID("id_aa64mmfr0_el1"),
        SYS_ID_AA64MMFR0_MASK,
        SYS_ID_AA64MMFR0_VALUE);
    bad |= check(
        "ID_AA64MMFR1_EL1",
        READ_ID("id_aa64mmfr1_el1"),
        SYS_ID_AA64MMFR1_MASK,
        SYS_ID_AA64MMFR1_VALUE);
    bad |= check(
        "ID_AA64MMFR2_EL1",
        READ_ID("id_aa64mmfr2_el1"),
        SYS_ID_AA64MMFR2_MASK,
        SYS_ID_AA64MMFR2_VALUE);
    show("MIDR_EL1        ", READ_ID("midr_el1"));
    if (bad) {
        SAY("idregs: NOT the baseline\n");
        cell_exit(1);
    }
    SAY("idregs: the baseline\n");
    cell_exit(0);
}

-- expect: same
-- The raw subset (lang.md 2, "Raw code"): asm, at, align, section.
raw fn flush = asm "dsb ishst";
raw fn sctlr v int = asm "msr sctlr_el1, {v}" v;
raw fn two a int, b int = asm "add {a}, {a}, {b}" a b;
raw fn ring -> int = { let r = at 0x43FF0000 Ring; let d = at 0x09000000 u32; r.head + d; };
global tables fix 512 u64 align 4096 section ".bss.pgtable";
global vectors fix 2048 byte align 2048;
global placed int section ".data.placed" = 1;

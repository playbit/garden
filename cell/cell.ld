/* cell/cell.ld: one flat image, _start at its first byte.
 *
 * The three numbers below mirror cell/sys.h: 0x40000000 is SYS_CELL_RAM_IPA
 * (cell_init checks at boot that the link address and the boot info agree),
 * 0x7FED0000 is SYS_STACK_BOTTOM, the bottom of the 1 MiB native stack, and
 * 0x100000 is SYS_POOL_MIN, the least the page pool between the end of .bss
 * and the native stack may hold (docs/stacks.md 3).
 *
 * The link drops every section nothing reached from _start refers to
 * (--gc-sections, Makefile: APP_LD). The vectors, the translation tables
 * and the fault stack are reached through the relocations of cell/start.S,
 * cell/mmu.S and cell/vectors.S; a section found by no relocation, by
 * address or by a symbol the linker makes, would need a KEEP here.
 */
ENTRY(_start)
SECTIONS {
  . = 0x40000000;
  __image_start = .;
  .text : {
    KEEP(*(.text._start))   /* first byte of the image */
    *(.text.vectors)        /* 2 KiB aligned by its own .balign */
    *(.text .text.*)
  }
  .rodata : {
    *(.rodata.pgtable)      /* 4 KiB aligned translation tables */
    *(.rodata .rodata.*)
  }
  .got : { *(.got .got.plt) }
  .data : { *(.data .data.*) }
  __image_end = .;
  /* In no image and zeroed by no one: zero because sv's RAM is
   * (cell/sys.h, SYS_CELL_RAM_SIZE), and so not backed by the host until
   * it is touched, however large. */
  .bss (NOLOAD) : {
    . = ALIGN(16);
    *(.bss .bss.*)
    *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  }
  /DISCARD/ : { *(.eh_frame) *(.note.*) *(.comment) }
  ASSERT(SIZEOF(.got) == 0, "the image must not need a GOT (-fno-pic)")
  /* The pool: at least SYS_POOL_MIN between the end of .bss and the native stack. */
  ASSERT(__bss_end <= 0x7FED0000 - 0x100000, "image + .bss leave less than 1 MiB of page pool")
}

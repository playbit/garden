/* cell/cell.ld: one flat image, _start at its first byte.
 *
 * The three numbers below mirror cell/sys.h: 0x40000000 is SYS_CELL_RAM_IPA
 * (cell_init checks at boot that the link address and the boot info agree),
 * 0x43ED0000 is SYS_STACK_BOTTOM, the bottom of the 1 MiB native stack, and
 * 0x100000 is SYS_POOL_MIN, the least the page pool between the end of .bss
 * and the native stack may hold (docs/stacks.md 3). Below .bss are the
 * image and .noinit, which is in no image and counts toward that all the
 * same.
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
  /* Memory a program writes before it reads: not in the image, not zeroed
   * at the start, and so not backed by the host until it is touched. For a
   * large buffer that is seldom used (apps/gateway.c, the shot). Before
   * .bss, so that the pool begins at .bss's end as it did. */
  .noinit (NOLOAD) : {
    . = ALIGN(16);
    *(.bss.noinit)
  }
  .bss (NOLOAD) : {
    . = ALIGN(16);
    __bss_start = .;
    *(.bss .bss.*)
    *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  }
  /DISCARD/ : { *(.eh_frame) *(.note.*) *(.comment) }
  ASSERT(SIZEOF(.got) == 0, "the image must not need a GOT (-fno-pic)")
  /* The pool: at least SYS_POOL_MIN between the end of .bss and the native stack. */
  ASSERT(__bss_end <= 0x43ED0000 - 0x100000, "image + .noinit + .bss leave less than 1 MiB of page pool")
}

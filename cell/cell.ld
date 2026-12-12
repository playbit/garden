/* cell/cell.ld: one flat binary, _start at its first byte.
 *
 * The numbers below mirror cell/sys.h: 0x40000000 is SYS_CELL_RAM_IPA
 * (cell_init checks at boot that the link address and the boot info agree),
 * 0x7FE00000 is SYS_BOOT_BLOCK_IPA, the boot state's block, which the page
 * pool steps over, 0x80000 is SYS_POOL_MIN, the least the page pool
 * between the end of .bss and there may hold (docs/stacks.md 3), 0x200000
 * is SYS_BLOCK_SIZE and 511 is SYS_RAM_BLOCKS_MAX.
 *
 * __ram_blocks is the binary's word, at byte SYS_BINARY_RAM (cell/start.S):
 * the blocks from RAM's base that the binary, .bss and SYS_POOL_MIN of the
 * pool take, which Bedrock commits at the start, and which cell_stack_init
 * checks against the same sum made from cell/sys.h. __binary_shared is the
 * shared word, at byte SYS_BINARY_SHARED: the end of .rodata.
 *
 */
ENTRY(_start)
SECTIONS {
  . = 0x40000000;
  __binary_start = .;
  .text : {
    *(.text._start)   /* ENTRY keeps the selected start first */
    *(.text .text.*)
  }
  .rodata : {
    *(.rodata .rodata.*)
  }
  /* The binary's shared word, at byte SYS_BINARY_SHARED (cell/start.S):
   * the bytes up to here, which Bedrock may map read-execute from the binary's
   * object into every cell that runs it rather than copy them. Nothing
   * above writes: .got is empty, and .data starts the writable part. */
  __binary_shared = . - 0x40000000;
  .got : { *(.got .got.plt) }
  .data : { *(.data .data.*) }
  .assets : { KEEP(*(.garden.assets)) } /* ordered Blob IDs, no payload */
  .program : { KEEP(*(.garden.program)) } /* optional G interface at the end of the flat bytes */
  __binary_end = .;
  /* In no binary and zeroed by no one: zero because Bedrock's RAM is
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
  ASSERT(SIZEOF(.got) == 0, "the binary must not need a GOT (-fno-pic)")
  /* The pool: at least SYS_POOL_MIN between the end of .bss and the boot state's block. */
  ASSERT(__bss_end <= 0x7FE00000 - 0x80000, "binary + .bss leave less than 512 KiB of page pool")
  __ram_blocks = (ALIGN(__bss_end + 0x80000, 0x200000) - 0x40000000) / 0x200000;
  ASSERT(__ram_blocks >= 1 && __ram_blocks <= 511, "the binary's word is not a count of RAM's blocks")
}
